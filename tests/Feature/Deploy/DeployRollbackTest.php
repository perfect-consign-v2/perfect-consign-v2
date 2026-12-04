<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Deploy;

use PHPUnit\Framework\TestCase;

/**
 * bin/deploy-demo.sh rollback, deploy-key and dotfile guard, and the workflow
 * pins. The behavior tests run the real script against a throwaway git origin
 * with php, curl and stat stubbed, so no host, database or network is touched.
 */
final class DeployRollbackTest extends TestCase
{
    private string $sandbox = '';

    protected function tearDown(): void
    {
        if ($this->sandbox !== '' && is_dir($this->sandbox)) {
            self::removeTree($this->sandbox);
        }
    }

    public function testDeployRecordsThePreviousCommitAndCarriesItAcrossTheReexec(): void
    {
        $script = self::read('bin/deploy-demo.sh');
        $prevAt = strpos($script, 'prev=$(git rev-parse --verify HEAD)');
        $exportAt = strpos($script, 'export DEPLOY_PREV_SHA="$prev"');
        $armAt = strpos($script, 'rollback_armed=1', (int) $exportAt);
        $resetAt = strpos($script, 'git reset --hard "$sha"');
        $execAt = strpos($script, 'exec bash "${root}/bin/deploy-demo.sh"');
        self::assertNotFalse($prevAt);
        self::assertNotFalse($exportAt);
        self::assertNotFalse($armAt);
        self::assertNotFalse($resetAt);
        self::assertNotFalse($execAt);
        self::assertGreaterThan($prevAt, $exportAt);
        self::assertGreaterThan($exportAt, $armAt);
        self::assertGreaterThan($armAt, $resetAt);
        self::assertGreaterThan($resetAt, $execAt);
        self::assertStringContainsString('prev="${DEPLOY_PREV_SHA:-}"', $script);
        self::assertStringContainsString('[[ ! "$prev" =~ ^[0-9a-f]{40}$ ]]', $script);
        self::assertStringContainsString('trap deploy_on_exit EXIT', $script);
        self::assertStringContainsString('shopt -s execfail', $script);

        $successAt = strpos($script, 'echo "deploy-demo: ${sha} is live at ${live}"');
        $disarmAt = strrpos($script, 'rollback_armed=0');
        $probeAt = strrpos($script, "\ndeploy_probe\n");
        self::assertNotFalse($successAt);
        self::assertNotFalse($disarmAt);
        self::assertNotFalse($probeAt);
        self::assertGreaterThan($probeAt, $disarmAt);
        self::assertGreaterThan($disarmAt, $successAt);
    }

    public function testRollbackReinstallsAndMigratesThePreviousTree(): void
    {
        $script = self::read('bin/deploy-demo.sh');
        $start = strpos($script, 'deploy_rollback() {');
        self::assertNotFalse($start);
        $end = strpos($script, "\n}\n", $start);
        self::assertNotFalse($end);
        $body = substr($script, $start, $end - $start);
        $order = [
            'git reset --hard "$prev"',
            'git clean -fd -- sql/',
            'install --no-dev --no-interaction --prefer-dist',
            'build:routes',
            '( set -e; deploy_migrate )',
            'deploy_probe || failed=1',
            'ROLLBACK INCOMPLETE',
            'exit "$status"',
        ];
        $at = 0;
        foreach ($order as $needle) {
            $found = strpos($body, $needle, $at);
            self::assertNotFalse($found, $needle);
            $at = $found;
        }
        self::assertStringContainsString('if [[ "$migrate_started" -eq 1 ]]; then', $body);
        self::assertStringContainsString("trap '' HUP INT TERM PIPE", $body);
    }

    public function testGuardRefusesAnExposedKeyOrADocrootThatServesDotfiles(): void
    {
        $guard = self::read('bin/deploy-guard.sh');
        self::assertStringContainsString('${DEPLOY_KEY:-${HOME}/.ssh/github_deploy}', $guard);
        self::assertStringContainsString('"$mode" != "600" && "$mode" != "400"', $guard);
        self::assertStringContainsString('"$key_real" == "$docroot"/*', $guard);
        self::assertStringContainsString('ls-files --error-unmatch', $guard);
        self::assertSame(1, preg_match("/^deploy_guard_dotfile_rule='([^']+)'$/m", $guard, $rule));

        $htaccess = str_replace("\r\n", "\n", self::read('public/.htaccess'));
        $line = $rule[1] ?? '';
        self::assertSame('RewriteRule (?:^|/)\. - [F,L]', $line);
        self::assertContains($line, explode("\n", $htaccess));
        self::assertStringContainsString('RewriteCond %{REQUEST_URI} !^/\.well-known/', $htaccess);

        foreach (['bin/deploy-demo.sh', 'bin/seed-demo.sh'] as $path) {
            $script = self::read($path);
            $guardAt = strpos($script, 'deploy_guard ');
            $fetchAt = strpos($script, 'git fetch origin master');
            self::assertNotFalse($guardAt, $path);
            self::assertNotFalse($fetchAt, $path);
            self::assertGreaterThan($guardAt, $fetchAt, $path);
            self::assertStringNotContainsString('deploy_key="${HOME}/.ssh/github_deploy"', $script, $path);
        }

        $deploy = self::read('bin/deploy-demo.sh');
        self::assertStringContainsString('for path in .htaccess .git/HEAD public/robots.txt; do', $deploy);
    }

    public function testEveryWorkflowPinsActionsAndDropsDefaultPermissions(): void
    {
        $files = glob(self::root() . '/.github/workflows/*.yml');
        self::assertIsArray($files);
        self::assertNotSame([], $files);
        foreach ($files as $file) {
            $yaml = str_replace("\r\n", "\n", (string) file_get_contents($file));
            self::assertMatchesRegularExpression('/^permissions:/m', $yaml, $file);
            preg_match_all('/^\s*(?:-\s+)?uses:\s*(.+)$/m', $yaml, $uses);
            foreach ($uses[1] as $ref) {
                self::assertMatchesRegularExpression(
                    '#^[A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@[0-9a-f]{40} \# v?\d+(\.\d+)*$#',
                    trim($ref),
                    $file
                );
            }
        }

        $deploy = self::read('.github/workflows/deploy-demo.yml');
        self::assertStringContainsString("github.event_name == 'workflow_dispatch' && github.ref == 'refs/heads/master'", $deploy);
        self::assertStringContainsString("github.event.workflow_run.event == 'push'", $deploy);
        self::assertStringContainsString("github.event.workflow_run.head_branch == 'master'", $deploy);
        self::assertStringContainsString('github.event.workflow_run.head_repository.full_name == github.repository', $deploy);
    }

    public function testAFailedStepRollsBackToThePreviousCommit(): void
    {
        $box = $this->box();
        $result = $this->deploy($box, $box['b'], ['FAIL_ON' => 'install']);
        self::assertSame(3, $result['code'], $result['out']);
        self::assertSame($box['a'], $this->head($box), $result['out']);
        self::assertStringContainsString('rolling back to ' . $box['a'], $result['out']);
        self::assertStringContainsString('rolled back to ' . $box['a'] . '; ' . $box['b'] . ' is NOT live', $result['out']);
        $log = (string) file_get_contents($box['log']);
        self::assertMatchesRegularExpression('#^\[' . $box['a'] . '\] \S*/composer\.phar --working-dir=\S+ install #m', $log);
        self::assertMatchesRegularExpression('#^\[' . $box['a'] . '\] \S*/composer\.phar --working-dir=\S+ build:routes$#m', $log);
        self::assertStringNotContainsString('migrate.php', $log);
    }

    public function testAFailureAfterMigrateMigratesThePreviousTreeAgain(): void
    {
        $box = $this->box();
        $result = $this->deploy($box, $box['b'], ['FAIL_ON' => 'tenant-all']);
        self::assertSame(3, $result['code'], $result['out']);
        self::assertSame($box['a'], $this->head($box), $result['out']);
        $log = (string) file_get_contents($box['log']);
        self::assertStringContainsString('[' . $box['a'] . '] ' . $box['bwork'] . '/bin/migrate.php platform' . "
", $log);
        self::assertStringContainsString('[' . $box['a'] . '] ' . $box['bwork'] . '/bin/migrate.php tenant-all' . "
", $log);
    }

    public function testAFailedHealthCheckRollsBackAndSaysWhenTheRollbackIsIncomplete(): void
    {
        $box = $this->box();
        $result = $this->deploy($box, $box['b'], ['PROBE_CODE' => '200']);
        self::assertSame(1, $result['code'], $result['out']);
        self::assertSame($box['a'], $this->head($box), $result['out']);
        self::assertStringContainsString('.htaccess returned 200', $result['out']);
        self::assertStringContainsString('ROLLBACK INCOMPLETE', $result['out']);
    }

    public function testATipThatDropsTheDotfileRuleIsRolledBack(): void
    {
        $box = $this->box();
        $this->git(dirname($box['work']) . '/src', 'push', '-q', 'origin', $box['c'] . ':refs/heads/master');
        $result = $this->deploy($box, $box['c'], []);
        self::assertSame(1, $result['code'], $result['out']);
        self::assertSame($box['a'], $this->head($box), $result['out']);
        self::assertStringContainsString('does not deny dotfiles', $result['out']);
    }

    public function testAPreviousFirstPassWithoutTheVariableFallsBackToTheReflog(): void
    {
        $box = $this->box();
        $this->git($box['work'], 'reset', '-q', '--hard', $box['b']);
        $result = $this->deploy($box, $box['b'], ['FAIL_ON' => 'install', 'DEPLOY_REEXEC' => '1']);
        self::assertSame(3, $result['code'], $result['out']);
        self::assertSame($box['a'], $this->head($box), $result['out']);
    }

    public function testADeployThatSucceedsStaysOnTheTip(): void
    {
        $box = $this->box();
        $result = $this->deploy($box, $box['b'], []);
        self::assertSame(0, $result['code'], $result['out']);
        self::assertSame($box['b'], $this->head($box));
        self::assertStringContainsString($box['b'] . ' is live at', $result['out']);
    }

    public function testTheKeyMustBePrivateAndOutsideTheDocumentRoot(): void
    {
        $box = $this->box();
        $loose = $this->deploy($box, $box['b'], ['STAT_MODE' => '644']);
        self::assertSame(1, $loose['code'], $loose['out']);
        self::assertStringContainsString('the deploy key must be 600 or 400', $loose['out']);
        self::assertSame($box['a'], $this->head($box));

        copy(dirname($box['work']) . '/home/.ssh/github_deploy', $box['work'] . '/public/k');
        $inside = $this->deploy($box, $box['b'], ['DEPLOY_KEY' => $box['bwork'] . '/public/k']);
        self::assertSame(1, $inside['code'], $inside['out']);
        self::assertStringContainsString('is inside the web document root', $inside['out']);
        unlink($box['work'] . '/public/k');

        $dotted = $this->deploy($box, $box['b'], ['DEPLOY_KEY' => $box['bhome'] . '/.ssh/../.ssh/github_deploy']);
        self::assertSame(1, $dotted['code'], $dotted['out']);
        self::assertStringContainsString('DEPLOY_KEY must be an absolute path', $dotted['out']);
        self::assertSame($box['a'], $this->head($box));
    }

    /**
     * @return array{work: string, log: string, bwork: string, bhome: string, bstub: string, blog: string, a: string, b: string, c: string}
     */
    private function box(): array
    {
        $bash = $this->bash();
        $this->sandbox = sys_get_temp_dir() . '/deploy-rollback-' . bin2hex(random_bytes(6));
        $root = str_replace('\\', '/', $this->sandbox);
        foreach (['/src/bin', '/src/public', '/home/.ssh', '/stub'] as $dir) {
            mkdir($root . $dir, 0700, true);
        }
        $deploy = str_replace(
            "\nphp_bin=/opt/plesk/php/8.5/bin/php\n",
            "\nphp_bin=\"\${FAKE_PHP}\"\n",
            str_replace("\r\n", "\n", self::read('bin/deploy-demo.sh'))
        );
        file_put_contents($root . '/src/bin/deploy-demo.sh', $deploy);
        file_put_contents($root . '/src/bin/deploy-guard.sh', str_replace("\r\n", "\n", self::read('bin/deploy-guard.sh')));
        $htaccess = str_replace("\r\n", "\n", self::read('public/.htaccess'));
        file_put_contents($root . '/src/public/.htaccess', $htaccess);
        file_put_contents($root . '/src/public/robots.txt', "User-agent: *\n");
        file_put_contents($root . '/src/.gitignore', "composer.phar\n.env\n");
        file_put_contents($root . '/home/.ssh/github_deploy', 'key');

        file_put_contents($root . '/stub/php', <<<'SH'
            #!/bin/bash
            head=$(git -C "$WORK" rev-parse HEAD)
            echo "[$head] $*" >> "$STUB_LOG"
            if [[ "$head" == "${FAIL_HEAD:-none}" && -n "${FAIL_ON:-}" ]]; then
                for a in "$@"; do
                    if [[ "$a" == *"$FAIL_ON"* ]]; then
                        echo "stub fail $a" >&2
                        exit 3
                    fi
                done
            fi
            exit 0
            SH . "\n");
        file_put_contents($root . '/stub/curl', <<<'SH'
            #!/bin/bash
            case "$*" in
                *"-D -"*) printf 'HTTP/1.1 200 OK\r\nSet-Cookie: s=1; Secure; HttpOnly\r\n\r\n' ;;
                *) printf '%s' "${PROBE_CODE:-404}" ;;
            esac
            SH . "\n");
        file_put_contents($root . '/stub/stat', <<<'SH'
            #!/bin/bash
            echo "${STAT_MODE:-600} $(id -u)"
            SH . "\n");

        $src = $root . '/src';
        $this->git($root, 'init', '-q', '--bare', 'origin.git');
        $this->git($src, 'init', '-q', '-b', 'master');
        $this->git($src, 'config', 'core.autocrlf', 'false');
        $this->git($src, 'add', '-A');
        $this->commit($src, 'A');
        file_put_contents($src . '/public/robots.txt', "User-agent: *\nDisallow: /\n");
        $this->commit($src, 'B');
        file_put_contents($src . '/public/.htaccess', str_replace("RewriteRule (?:^|/)\\. - [F,L]\n", '', $htaccess));
        $this->commit($src, 'C');
        $this->git($src, 'remote', 'add', 'origin', $root . '/origin.git');
        // origin/master is B; C (the tip that drops the dotfile rule) is pushed by its own test.
        $this->git($src, 'push', '-q', 'origin', 'HEAD~1:refs/heads/master');
        $c = $this->git($src, 'rev-parse', 'HEAD');
        $b = $this->git($src, 'rev-parse', 'HEAD~1');
        $a = $this->git($src, 'rev-parse', 'HEAD~2');

        $this->git($root, '-c', 'core.autocrlf=false', 'clone', '-q', $root . '/origin.git', 'work');
        $work = $root . '/work';
        $this->git($work, 'config', 'core.autocrlf', 'false');
        $this->git($work, 'reset', '-q', '--hard', $a);
        file_put_contents($work . '/.env', "APP_ENV=production\nPC2_ADMIN_PATH=/abcdefghijklmnop-q\nPC2_PUBLIC_ORIGIN=https://demo.example\n");
        file_put_contents($work . '/composer.phar', '');
        file_put_contents($root . '/log', '');
        $shell = self::runProcess($bash, ['-c', 'chmod +x stub/php stub/curl stub/stat && pwd'], $root);
        self::assertSame(0, $shell['code'], $shell['out'] . $shell['err']);
        // The paths as bash spells them (Git Bash turns C:/x into /c/x).
        $at = trim($shell['out']);

        return [
            'work' => $work,
            'log' => $root . '/log',
            'bwork' => $at . '/work',
            'bhome' => $at . '/home',
            'bstub' => $at . '/stub',
            'blog' => $at . '/log',
            'a' => $a,
            'b' => $b,
            'c' => $c,
        ];
    }

    /**
     * @param array{work: string, log: string, bwork: string, bhome: string, bstub: string, blog: string, a: string, b: string, c: string} $box
     * @param array<string, string> $env
     * @return array{code: int, out: string, err: string}
     */
    private function deploy(array $box, string $sha, array $env): array
    {
        $vars = [
            'HOME' => $box['bhome'],
            'WORK' => $box['bwork'],
            'STUB_LOG' => $box['blog'],
            'FAKE_PHP' => $box['bstub'] . '/php',
            'FAIL_HEAD' => $sha,
            'DEPLOY_SHA' => $sha,
        ] + $env;
        $assign = '';
        foreach ($vars as $name => $value) {
            $assign .= $name . '=' . escapeshellarg($value) . ' ';
        }
        $command = 'export PATH=' . escapeshellarg($box['bstub']) . ':"$PATH"; unset DEPLOY_REEXEC DEPLOY_PREV_SHA DEPLOY_KEY DEPLOY_SKIP_MIGRATE; '
            . $assign . 'bash bin/deploy-demo.sh 2>&1';

        return self::runProcess($this->bash(), ['-c', $command], $box['work']);
    }

    /**
     * @param array{work: string} $box
     */
    private function head(array $box): string
    {
        return $this->git($box['work'], 'rev-parse', 'HEAD');
    }

    private function commit(string $dir, string $message): void
    {
        $this->git($dir, 'add', '-A');
        $this->git($dir, '-c', 'user.email=deploy@deploy.test', '-c', 'user.name=deploy', 'commit', '-q', '-m', $message);
    }

    private function git(string $dir, string ...$args): string
    {
        $result = self::runProcess('git', array_values($args), $dir);
        self::assertSame(0, $result['code'], 'git ' . implode(' ', $args) . ': ' . $result['out'] . $result['err']);

        return trim($result['out']);
    }

    private function bash(): string
    {
        $bash = getenv('DEPLOY_TEST_BASH');
        if (is_string($bash) && $bash !== '') {
            return $bash;
        }
        if (PHP_OS_FAMILY === 'Windows') {
            self::markTestSkipped('Set DEPLOY_TEST_BASH to Git Bash to run the deploy script on Windows.');
        }

        return 'bash';
    }

    /**
     * @param list<string> $args
     * @return array{code: int, out: string, err: string}
     */
    private static function runProcess(string $program, array $args, string $cwd): array
    {
        $process = proc_open([$program, ...$args], [1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes, $cwd);
        self::assertIsResource($process);
        $out = (string) stream_get_contents($pipes[1]);
        $err = (string) stream_get_contents($pipes[2]);
        fclose($pipes[1]);
        fclose($pipes[2]);

        return ['code' => proc_close($process), 'out' => $out, 'err' => $err];
    }

    private static function read(string $path): string
    {
        $content = file_get_contents(self::root() . '/' . $path);
        self::assertIsString($content, $path);

        return $content;
    }

    private static function root(): string
    {
        return dirname(__DIR__, 3);
    }

    private static function removeTree(string $dir): void
    {
        $items = new \RecursiveIteratorIterator(
            new \RecursiveDirectoryIterator($dir, \FilesystemIterator::SKIP_DOTS),
            \RecursiveIteratorIterator::CHILD_FIRST
        );
        foreach ($items as $item) {
            /** @var \SplFileInfo $item */
            $path = $item->getPathname();
            if ($item->isDir() && !$item->isLink()) {
                rmdir($path);
            } else {
                @chmod($path, 0600);
                unlink($path);
            }
        }
        rmdir($dir);
    }
}
