<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Backup;

/**
 * Whether a backup carries the owners' password hashes.
 *
 * An owner download goes to one owner's computer, so it never carries any owner's password hash:
 * every owner row is kept (email, username, sign-in switch, verification time) with the password
 * locked, and each owner restored from it chooses a new password through Forgot password. A
 * platform copy (the nightly STALL_BACKUP_DIR file, `bin/pull-tenant.php`, the backup proof) stays
 * on operator storage and keeps the full rows, so a restore signs in as before.
 */
enum OwnerSecrets: string
{
    case Withheld = 'withheld';
    case Kept = 'kept';
}
