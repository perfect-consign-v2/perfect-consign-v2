<?php

declare(strict_types=1);

use PerfectApp\Container\Container;
use PerfectApp\Routing\Router;
use PerfectApp\Session\Session;
use PerfectConsign\Bootstrap\SignInDevice;
use PerfectConsign\Bootstrap\MallApp;
use PerfectConsign\Bootstrap\RegisterFeatures;
use PerfectConsign\Bootstrap\SignedInVisitor;
use PerfectConsign\Feature\Admin\AdminPath;
use PerfectConsign\Feature\Admin\AdminRouter;
use PerfectConsign\Feature\Inventory\PhotoFacts;
use PerfectConsign\Feature\Inventory\ServerPhotoFacts;
use PerfectConsign\Shared\Mail\DatabaseMailGate;
use PerfectConsign\Shared\Mail\MailGate;
use PerfectConsign\Shared\Database\AppDatabase;
use PerfectConsign\Shared\Http\AppEnvironment;
use PerfectConsign\Shared\Http\AssetServer;
use PerfectConsign\Shared\Http\DatabaseConfig;
use PerfectConsign\Shared\Http\EdgeFile;
use PerfectConsign\Shared\Http\EmptyNotFound;
use PerfectConsign\Shared\Http\EnvFile;
use PerfectConsign\Shared\Http\ErrorHandling;
use PerfectConsign\Shared\Http\ProbeBanStore;
use PerfectConsign\Shared\Http\ProbeShield;
use PerfectConsign\Shared\Http\QuietMiss;
use PerfectConsign\Shared\Http\Request;
use PerfectConsign\Shared\Http\RequestCoverage;
use PerfectConsign\Shared\Http\RequestId;
use PerfectConsign\Shared\Http\RequestFactory;
use PerfectConsign\Shared\Http\RequestRefused;
use PerfectConsign\Shared\Http\ResponseSent;
use PerfectConsign\Shared\Http\ServerUploadOrigin;
use PerfectConsign\Shared\Http\TlsSignal;
use PerfectConsign\Shared\Http\UploadOrigin;
use PerfectConsign\Shared\Http\View;
use PerfectConsign\Shared\Log\PrivateLog;
use PerfectConsign\Shared\Mail\PlatformOperatorNotice;
use Psr\Log\LoggerInterface;

require dirname(__DIR__) . '/vendor/autoload.php';
ErrorHandling::keepArgumentsOutOfTraces();
EnvFile::applyWeb(dirname(__DIR__) . DIRECTORY_SEPARATOR . '.env');
if (!AppEnvironment::known(getenv('APP_ENV'))) {
    http_response_code(500);
    header('Content-Type: text/plain; charset=utf-8');
    echo AppEnvironment::refusal();
    exit;
}

$coverageDirectory = getenv('PC_COVERAGE');
$coverageStarted = RequestCoverage::enable($coverageDirectory, getenv('APP_ENV'));
register_shutdown_function(static function () use ($coverageStarted, $coverageDirectory): void {
    RequestCoverage::flush($coverageStarted, $coverageDirectory);
});

$debug = ErrorHandling::exposeDetails(getenv('APP_ENV'), getenv('APP_DEBUG'));
ErrorHandling::applyDisplayErrors($debug);
error_reporting(E_ALL);

try {
    $logger = PrivateLog::logger(dirname(__DIR__), 'app.log');
    $probeLog = PrivateLog::logger(dirname(__DIR__), 'probe.log');
} catch (RuntimeException) {
    http_response_code(500);
    header('Content-Type: text/html; charset=utf-8');
    echo 'The log directory could not be created.';
    exit;
}
$operatorNotices = new PlatformOperatorNotice($logger);
ErrorHandling::register($logger, $operatorNotices);

$trustedProxies = getenv('PC2_TRUSTED_PROXIES');
$trustedProxies = is_string($trustedProxies) ? $trustedProxies : '';
$https = TlsSignal::secure($_SERVER, $trustedProxies);

ini_set('session.use_strict_mode', '1');
ini_set('session.use_only_cookies', '1');
session_set_cookie_params([
    'httponly' => true,
    'samesite' => 'Lax',
    'path' => '/',
    'secure' => $https,
]);
header('Content-Type: text/html; charset=utf-8');
header('X-Content-Type-Options: nosniff');
header('Referrer-Policy: same-origin');
header('X-Frame-Options: DENY');
header(
    "Content-Security-Policy: default-src 'self'; base-uri 'self'; form-action 'self'; "
    . "frame-ancestors 'none'; object-src 'none'; script-src 'self'; style-src 'self'; "
    . "img-src 'self' data:; font-src 'self'; connect-src 'self'; worker-src 'self'"
);
if ($https) {
    header('Strict-Transport-Security: max-age=86400');
}

$requestId = bin2hex(random_bytes(8));
$request = null;
$shield = null;
$pdo = null;
$countOutcome = false;
$signedIn = false;
$routeMissed = false;
$session = null;
try {
    ob_start();
    $request = RequestFactory::fromGlobals();
    if (str_starts_with($request->path, '/assets/')) {
        AssetServer::send($request->path);

        return;
    }
    if (EdgeFile::send($request->path)) {
        return;
    }
    if (QuietMiss::matches($request->path)) {
        EmptyNotFound::send();

        return;
    }
    $adminPath = AdminPath::fromEnv();
    $pdo = (new AppDatabase())->connect(DatabaseConfig::fromEnv());
    $shield = new ProbeShield(new ProbeBanStore($pdo), $probeLog, $logger);
    if (SignedInVisitor::hasCookie($_COOKIE)) {
        $session = new Session();
        $signedIn = SignedInVisitor::present($session, $request);
    }
    if ($shield->blocked($request, $signedIn)) {
        EmptyNotFound::send();

        return;
    }
    $countOutcome = true;
    $container = new Container();
    $container->set(PDO::class, $pdo);
    $container->set(LoggerInterface::class, $logger);
    $container->set(PhotoFacts::class, ServerPhotoFacts::class);
    $container->set(MailGate::class, DatabaseMailGate::class);
    $container->set(UploadOrigin::class, ServerUploadOrigin::class);
    $container->set(AdminPath::class, $adminPath);
    $container->set(Session::class, static function () use (&$session): Session {
        return $session ??= new Session();
    });
    $container->set(Request::class, $request);
    $container->set(SignInDevice::class, new SignInDevice($_COOKIE, $https));
    $container->set(RequestId::class, new RequestId($requestId));
    $container->set(View::class, new View(dirname(__DIR__) . DIRECTORY_SEPARATOR . 'src'));
    $container->set(MallApp::class, $container->get(MallApp::class));
    $featureDirectory = dirname(__DIR__) . DIRECTORY_SEPARATOR . 'src' . DIRECTORY_SEPARATOR . 'Feature';
    $adminRouter = new AdminRouter($adminPath);
    $adminRouter->register($featureDirectory);
    if (!$adminRouter->dispatch($request->path, $request->method, $container)) {
        $router = new Router($container);
        $router->setNotFoundHandler(static function () use ($container, &$routeMissed): void {
            $routeMissed = true;
            $app = $container->get(MallApp::class);
            if (!$app instanceof MallApp) {
                throw new LogicException('the container has no MallApp');
            }
            $app->notFound(MallApp::MISS_ROUTE);
        });
        RegisterFeatures::register($router, $featureDirectory);
        $router->dispatch($request->path, $request->method);
    }
} catch (ResponseSent) {
    return;
} catch (RequestRefused $refused) {
    $logger->warning('request refused', [
        'request_id' => $requestId,
        'reason' => $refused->getMessage(),
    ]);
    while (ob_get_level() > 0) {
        ob_end_clean();
    }
    if (!headers_sent()) {
        http_response_code(400);
        header('Content-Type: text/plain; charset=utf-8');
    }
    echo 'The request could not be read.';
} catch (Throwable $error) {
    $fault = [
        'file' => $error->getFile(),
        'line' => $error->getLine(),
        'trace' => $error->getTraceAsString(),
        'request_id' => $requestId,
        'method' => $request->method ?? ($_SERVER['REQUEST_METHOD'] ?? ''),
        'path' => $request->path ?? ($_SERVER['REQUEST_URI'] ?? ''),
        'message' => $error->getMessage(),
    ];
    $logger->error($error->getMessage(), $fault);
    $operatorNotices->serverFailed('uncaught exception', $fault);
    while (ob_get_level() > 0) {
        ob_end_clean();
    }
    if (!headers_sent()) {
        http_response_code(500);
        header('Content-Type: text/html; charset=utf-8');
    }
    echo $debug
        ? htmlspecialchars($error->getMessage(), ENT_QUOTES | ENT_SUBSTITUTE | ENT_HTML5, 'UTF-8')
        : 'The page could not be shown.';
} finally {
    if ($pdo instanceof PDO) {
        if ($pdo->inTransaction()) {
            $pdo->rollBack();
        }
        $pdo->exec('RESET ROLE');
    }
    $status = http_response_code();
    if ($countOutcome && $shield instanceof ProbeShield && $request instanceof Request && is_int($status)) {
        $shield->finished($request, $status, $routeMissed, $signedIn);
    }
    RequestCoverage::flush($coverageStarted, $coverageDirectory);
}
