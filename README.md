# Yanushi

Yanushi is a modern, double-entry property management and tax reporting platform designed for landlords and property managers who value precision, auditability, and simplicity. Built with **Ruby on Rails 8**, **PostgreSQL**, **Hotwire (Turbo + Stimulus)**, and custom **Yanushi UI** design tokens on Tailwind CSS, Yanushi provides an immutable ledger foundation for managing rental properties, tenancies, automated ingestion, and tax compliance.

---

## Application Structure & Navigation

Each entity you own property through (yourself, an LLC, a trust) is a separate workspace with its own properties, books, and settings. A workspace lives at `/e/:entity_id`, and `/` opens the one you used last. It has 5 primary areas and a secondary accounting section, at these paths inside the workspace:

- **📊 Overview (`/`)**: What needs attention (imports to review, failed uploads, overdue tenancies, Schedule E work), then a portfolio summary, the property list, and recent activity.
- **🏠 Portfolio (`/portfolio`)**: Multi-unit and single-family property management with unit-level tracking, tenancy agreements, co-tenants, and tenant directories.
- **💳 Money (`/money`)**: Activity across the whole portfolio with period totals, plus the lists of receipts and expenses.
- **📥 Inbox (`/inbox`)**: Automated source document ingestion for bank statements and digital receipts with live Action Cable status broadcasts, smart matching, and review queues.
- **📑 Reports (`/reports`)**: Tax year readiness tracking and IRS Schedule E tax worksheets, review resolution workflows, PDF exports, and tax year locking.
- **📒 Accounting (`/accounts`)**: Bank and card accounts, transfers, opening balances, and the double-entry journal postings behind every balance.

Tenants you invite sign in to a separate read-only portal at `/tenant`.

---

## Core Features

- **🏠 Property Portfolio**: Manage multi-unit and single-family properties with unit-level tracking, occupancy status, and property-scoped financial reporting.
- **🏢 Entities**: Keep each owner's books apart. Every property, party, account, and journal entry belongs to one entity, and access is checked against the user's memberships.
- **👥 Parties & Tenancies**: Track tenant parties, flexible tenancy agreements (fixed-term and periodic), versioned rent terms, and multiple co-tenants per tenancy.
- **📒 Immutable Double-Entry Ledger**: Every financial event (rent charge, fee, receipt, expense, security deposit, transfer, capital improvement, depreciation, opening balance) posts balanced debit and credit entries to a 100% auditable general ledger.
- **💳 Tenancy Running Accounts**: Dynamic ledger-backed tenant balances eliminating fragile direct-payment linking. Easily generate rent charges, assess late fees, bill utility reimbursements, record multi-payer receipts, forgive small shortfalls on a charge, and export statements as PDF or CSV.
- **🛡️ Security Deposit Custody**: Separate trust liability accounting for security deposits with dedicated custody tracking, refunds, and charge settlements.
- **🏦 Accounts & Transfers**: Track checking, deposit escrow, and credit card accounts, move money between them, and bring in opening balances from before you started.
- **🧾 Split Expenses**: Divide one payment into lines, such as a mortgage payment into interest, principal, and lender escrow, or a shared bill across several properties.
- **🔨 Capital Assets & Depreciation**: Record improvements as fixed assets and post yearly depreciation to Schedule E Line 18.
- **🔒 Closed Books**: Close the books through a date, or lock a filed tax year, so nothing on or before it can be posted, voided, or corrected until you reopen it with a reason.
- **🔑 Tenant Portal**: Invite a tenant by email to see their own balance, activity, statements, payment receipts, and deposit history.
- **📄 Automated Source Document Ingestion**: Upload bank and card exports (CSV, OFX, QFX), Chase statement PDFs, and digital receipts (Venmo, Zelle). Yanushi automatically parses money in and money out, deduplicates documents via SHA-256, flags likely duplicate payments across documents, and provides an interactive confirmation queue that records each item as a receipt, deposit, expense, or transfer.
- **📑 IRS Schedule E Tax Reporting**: Generate Schedule E tax worksheets and PDFs with property classifications (Codes 1–5, 7–8), cash-basis rental income calculation (Line 3), standardized expense categorization, review resolution workflows, and PDF export with Line 19 itemized statements.

---

## Architecture Highlights

```
+-----------------------------------------------------------------------------------+
|                                DOMAIN LAYER                                       |
|  Property | RentableUnit | Party | Tenancy | RentTerm | Charge | ChargeWaiver     |
|  Receipt | Expense | SecurityDeposit | Transfer | CapitalAsset                    |
|  DepreciationEntry | OpeningBalance | SourceDocument | ImportedTransaction        |
+-----------------------------------------------------------------------------------+
                                         |
                                         v
+-----------------------------------------------------------------------------------+
|                              ACCOUNTING LAYER                                     |
|  Accounting::PostEntryService | Accounting::PostingBuilder | ReverseEntryService  |
|  - Balanced double-entry postings (Debits > 0, Credits < 0, Sum = 0)              |
|  - Idempotent source events: (entity_id, source_type, source_id, event_type)      |
+-----------------------------------------------------------------------------------+
                                         |
                                         v
+-----------------------------------------------------------------------------------+
|                         IMMUTABLE LEDGER STORAGE                                  |
|  Account | JournalEntry | Posting                                                 |
+-----------------------------------------------------------------------------------+
```

See [Double-Entry Accounting Architecture](documentation/accounting_architecture.md) for detailed technical specifications, posting rules, and extension guidelines.

---

## Visual Workflows & Usage Examples

### 1. Overview: what needs attention
The Overview leads with actionable exceptions (imported transactions awaiting review, failed imports, overdue tenancies, properties not ready for Schedule E), then a compact portfolio summary, the property list, and recent activity.

![Overview](public/screenshots/overview.png)

---

### 2. Portfolio & property workspaces
Portfolio lists properties with occupancy and outstanding balance; Properties, Tenancies, and Parties are tabs of the same page. Each property is a workspace with Overview, Tenancies, Activity, and Tax tabs, each at its own URL.

![Portfolio](public/screenshots/portfolio.png)

![Property activity ledger](public/screenshots/property_activity.png)

---

### 3. Tenancy running accounts
The tenancy page answers what the tenancy owes and why: the running balance, then chronological account activity. Scheduled rent charges, receipts, and billed reimbursements drive the tenancy account, while property and maintenance expenses post separately to the property ledger.

![Tenancy running account](public/screenshots/tenancy.png)

Recording a receipt is a dialog over the tenancy page. The balance and activity update in place through Turbo Streams; validation errors re-render inside the dialog with the entered values intact.

![Record receipt dialog](public/screenshots/record_receipt_dialog.png)

---

### 4. Automated document ingestion & the review Inbox
Upload a bank or card export (CSV, OFX, QFX), a Chase statement PDF, or a digital receipt (Venmo, Zelle). Yanushi parses transaction metadata, deduplicates files via SHA-256, and matches payments to tenancies and expenses to your saved vendor rules. The Inbox separates Needs review, Processing & failed, and History; confirming an item removes it from the queue, updates the counts, and loads the next one.

![Upload a statement](public/screenshots/upload_statement.png)

![Inbox review queue](public/screenshots/inbox_review.png)

---

### 5. Reports & Schedule E
Reports shows which property and year still needs work. The Schedule E page is review-first: unresolved items come before the projected form, and PDF export becomes available once the property has a tax profile, every review decision is resolved, and the IRS form for that year is in `app/assets/pdfs/`. When every property is ready, Reports exports one PDF for the whole portfolio.

![Reports](public/screenshots/reports.png)

![Schedule E worksheet](public/screenshots/schedule_e.png)

---

## Getting Started

### Prerequisites

- Ruby 4.0+
- Rails 8.1+
- PostgreSQL 17+ (with `pg_catalog.plpgsql`, `btree_gist`, and `psql`/`pg_dump` CLI tools)

### Installation & Setup

1. Clone the repository:
   ```bash
   git clone https://github.com/chongfun/yanushi.git
   cd yanushi
   ```

2. Install dependencies:
   ```bash
   bundle install
   ```

3. Create the databases and load the schema. On a new database this also loads the demo data in `db/seeds.rb`:
   ```bash
   bin/rails db:prepare
   ```

4. Start the development server:
   ```bash
   bin/dev
   ```

Visit `http://localhost:3000` and sign in with the demo user from `db/seeds.rb`. There is no sign-up page. The seeds also create a demo tenant, who signs in on the same page and lands in the tenant portal.

---

## Testing & Quality Assurance

Yanushi maintains strict quality gates across tests, type safety, linting, and security:

```bash
# Run every check below, plus the seeds
bin/ci

# Run full test suite with coverage (system specs need Chrome)
bundle exec rspec

# Run it with one process per core, as GitHub Actions does
RAILS_ENV=test bundle exec parallel_test --exec "bin/rails db:test:prepare"
bin/rails tailwindcss:build
bundle exec parallel_rspec

# Run the Steep type checker
bundle exec steep check

# Run Ruby linter
bundle exec rubocop

# Run security audits
bin/brakeman --no-pager
bin/bundler-audit
bin/importmap audit
```

---

## Type Checking with RBS & Steep

Yanushi uses **RBS** and **Steep** for static type checking:
- Hand-written application signatures: `sig/app/`
- Generated Rails signatures: `sig/rbs_rails/`
- Third-party gem shims: `sig/shims/`

To regenerate Rails-aware signatures after a database migration or a route change:
```bash
bin/rails rbs_rails:all
bundle exec steep check
```

Regenerating drops a few lines that have to be put back. See [After Schema Migrations or Route Changes](sig/README.md#after-schema-migrations-or-route-changes).

---

## License

This project is licensed under the GNU Affero General Public License v3.0. See [LICENSE](LICENSE) for the full text.
