<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Http;

/**
 * The client sent a request this site will not read: a multi-file upload, or
 * a path, query, form field, or upload name that is not UTF-8 text (or holds a
 * NUL byte). public/index.php answers 400 and logs a warning. It is the
 * client's fault, so it is never a server error and never emails the operator.
 */
final class RequestRefused extends \InvalidArgumentException
{
}
