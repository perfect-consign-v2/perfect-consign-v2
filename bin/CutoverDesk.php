<?php

declare(strict_types=1);

use PerfectConsign\Bootstrap\DatabaseRole;
use PerfectConsign\Feature\Company\CompanyLines;
use PerfectConsign\Feature\Company\CompanyStore;
use PerfectConsign\Feature\Mall\MallSettings;
use PerfectConsign\Feature\Party\AssignmentBook;
use PerfectConsign\Feature\Party\PartyIdentity;
use PerfectConsign\Feature\Party\PartyStore;
use PerfectConsign\Feature\Payout\OccupiedPack;
use PerfectConsign\Feature\Payout\PayoutDisburser;
use PerfectConsign\Feature\Payout\PayoutRunChecks;
use PerfectConsign\Feature\Payout\PayoutRunLines;
use PerfectConsign\Feature\Payout\PayoutRunStore;
use PerfectConsign\Feature\Payout\PayoutSettler;
use PerfectConsign\Feature\Payout\PayoutStore;
use PerfectConsign\Feature\Payout\PayoutWindow;
use PerfectConsign\Feature\Payout\VendorClawback;
use PerfectConsign\Feature\Pos\CustomerStore;
use PerfectConsign\Feature\Pos\SalePoster;
use PerfectConsign\Feature\Pos\SaleReceipt;
use PerfectConsign\Feature\Pos\SaleReversal;
use PerfectConsign\Feature\Pos\SaleTickets;
use PerfectConsign\Feature\Pos\TicketBuyer;
use PerfectConsign\Feature\Pos\TicketCustomer;
use PerfectConsign\Feature\Pos\TicketLines;
use PerfectConsign\Feature\Pos\TicketPriceChange;
use PerfectConsign\Feature\Pos\TicketPricing;
use PerfectConsign\Feature\Pos\TicketQueue;
use PerfectConsign\Feature\Pos\TicketStore;
use PerfectConsign\Feature\Rent\RentStore;
use PerfectConsign\Ledger\JournalCash;
use PerfectConsign\Ledger\LedgerPeriods;
use PerfectConsign\Ledger\LedgerStore;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Database\Statements;

/**
 * The store's own services, wired the way the screens wire them, for the
 * cutover load. Every record the load makes goes through these, so it passes
 * the same checks as work done at the desk. The person acting is the store's
 * owner (the session is stamped as the demo loads stamp it), and each posting
 * runs inside a load day the rebuild opens (CutoverDays).
 */
final class CutoverDesk
{
    public readonly Statements $statements;

    public readonly \PerfectApp\Session\Session $session;

    public readonly LedgerStore $ledger;

    public readonly PostingFunctions $postings;

    public readonly \PerfectConsign\Bootstrap\SaleCeiling $ceiling;

    public readonly PartyIdentity $identity;

    public readonly PartyStore $parties;

    public readonly AssignmentBook $stays;

    public readonly CustomerStore $customers;

    public readonly TicketCustomer $shoppers;

    public readonly TicketPricing $pricing;

    public readonly TicketStore $tickets;

    public readonly TicketLines $lines;

    public readonly TicketBuyer $buyers;

    public readonly \PerfectConsign\Feature\Register\RegisterSession $drawers;

    public readonly SalePoster $poster;

    public readonly RentStore $rent;

    public readonly CompanyStore $company;

    public readonly MallSettings $mall;

    public readonly PayoutRunStore $runs;

    public readonly PayoutSettler $settler;

    public readonly PayoutDisburser $disburser;

    public readonly PayoutStore $payouts;

    public readonly \PerfectConsign\Bootstrap\JournalAudit $journalAudit;

    public function __construct(PDO $pdo)
    {
        $this->statements = new Statements($pdo);
        $this->ledger = new LedgerStore($pdo, $this->statements, new LedgerPeriods($pdo));
        // Postings run inside the load day's transaction, which already holds the replay.
        $this->postings = new PostingFunctions($pdo);
        $this->session = new \PerfectApp\Session\Session(null, false);
        $request = new \PerfectConsign\Shared\Http\Request('GET', '/', [], []);
        $auditLog = new \PerfectConsign\Bootstrap\AuditLog(
            $this->statements,
            $request,
            new \PerfectConsign\Shared\Http\RequestId('cutover-load'),
        );
        $actor = new \PerfectConsign\Bootstrap\Actor($this->session);
        $this->journalAudit = new \PerfectConsign\Bootstrap\JournalAudit(
            $actor,
            $auditLog,
            new \PerfectConsign\Feature\Admin\AdminSession($this->session),
            $this->statements,
        );
        $this->stays = new AssignmentBook($this->statements);
        $this->identity = new PartyIdentity($this->statements);
        $this->parties = new PartyStore($this->statements, $this->journalAudit, $this->stays, $this->identity);
        $this->pricing = new TicketPricing($this->statements);
        $this->ceiling = new \PerfectConsign\Bootstrap\SaleCeiling($this->statements, $actor, $this->journalAudit, $request);
        $this->customers = new CustomerStore($this->statements, $this->identity);
        $this->shoppers = new TicketCustomer($this->statements, $this->customers);
        $this->company = new CompanyStore($this->statements, new DatabaseRole($pdo), $pdo, new CompanyLines());
        $this->mall = new MallSettings($this->statements, $this->company, new \PerfectConsign\Feature\Mall\MallDay($this->statements));
        $this->buyers = new TicketBuyer($this->statements, $this->mall);
        $this->tickets = new TicketStore(
            $this->statements,
            $this->pricing,
            $this->buyers,
            new TicketQueue($this->statements, $this->pricing),
            $this->shoppers,
            $this->ceiling,
            new TicketPriceChange($this->statements, $this->pricing, $this->journalAudit),
        );
        $this->lines = new TicketLines($this->statements, $this->pricing);
        $clawback = new VendorClawback($this->postings, $this->statements);
        $reversals = new SaleReversal($this->ledger, $this->statements, $this->ceiling, $clawback, $this->postings);
        $this->poster = new SalePoster(
            $this->ledger,
            new SaleReceipt($this->ledger, $this->statements),
            new SaleTickets($this->statements),
            $reversals,
            $this->journalAudit,
            $this->postings,
            new JournalCash($pdo),
        );
        $this->drawers = new \PerfectConsign\Feature\Register\RegisterSession($this->statements, $this->postings, $this->journalAudit);
        $this->rent = new RentStore($this->statements, $this->mall, $this->postings);
        $this->runs = new PayoutRunStore($this->statements, new OccupiedPack($this->statements));
        $this->payouts = new PayoutStore($pdo, $this->statements, $this->runs, new PayoutWindow($this->statements));
        $lines = new PayoutRunLines($this->statements);
        $this->settler = new PayoutSettler($this->postings, $this->payouts, $this->runs, $lines, $this->journalAudit, $clawback);
        $this->disburser = new PayoutDisburser($this->postings, $this->runs, $lines, new PayoutRunChecks($this->statements), $this->journalAudit);
    }
}
