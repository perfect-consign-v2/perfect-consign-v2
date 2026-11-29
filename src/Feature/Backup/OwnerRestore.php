<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Backup;

use PDO;

/**
 * Replaces one mall's owners with the owners a backup carries, in one transaction: either every
 * owner row from the backup is in place, with its email, sign-in switch, credentials version,
 * verification time, and password hash, or the owners the mall had before are still there.
 *
 * @phpstan-import-type OwnerRow from PlatformSnapshot
 */
final class OwnerRestore
{
    /**
     * @param list<OwnerRow> $owners
     */
    public static function replace(PDO $pdo, string $tenantId, array $owners): void
    {
        if ($owners === []) {
            throw new BackupException('the backup has no owner, so the mall would have no one to sign in');
        }
        $pdo->beginTransaction();
        try {
            $pdo->prepare('DELETE FROM platform.owners WHERE tenant_id = ?::uuid')->execute([$tenantId]);
            $insert = $pdo->prepare(
                'INSERT INTO platform.owners
                    (id, tenant_id, username, password_hash, created_at, email,
                     credentials_version, can_sign_in, email_verified_at)
                 VALUES (?::uuid, ?::uuid, ?::text, ?::text, ?::timestamptz, ?::text,
                     ?::integer, ?::boolean, ?::timestamptz)'
            );
            foreach ($owners as $owner) {
                $insert->execute([
                    $owner['id'],
                    $tenantId,
                    $owner['username'],
                    $owner['password_hash'],
                    $owner['created_at'],
                    $owner['email'],
                    (string) $owner['credentials_version'],
                    $owner['can_sign_in'] ? 'true' : 'false',
                    $owner['email_verified_at'],
                ]);
            }
            $pdo->commit();
        } catch (\Throwable $error) {
            if ($pdo->inTransaction()) {
                $pdo->rollBack();
            }
            throw $error;
        }
    }
}
