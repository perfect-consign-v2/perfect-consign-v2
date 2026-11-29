-- Session A holds the snap's ticket, as a sync does first, posts the snap, and commits.
BEGIN;
SELECT status FROM tickets WHERE id = '01900000-0000-7000-8000-00000000f9e1' FOR UPDATE;
SELECT pg_sleep(6);
SELECT stall_sync_snap('01900000-0000-7000-8000-0000000009f1');
COMMIT;
