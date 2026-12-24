# Double-Entry Accounting Engine Architecture

## Overview

Yanushi features an immutable, append-only, ledger-backed double-entry accounting engine. All financial activity is recorded through balanced journal entries and postings: tenant charges, rental receipts, property expenses, security deposits, transfers, capital improvements, depreciation, and opening balances. Imported transactions post the same way once they are confirmed.

This document serves as the authoritative technical reference for the accounting subsystem, its boundaries with domain modules, its reporting projections, and the lifecycle of financial events.

---

## 1. Domain vs. Accounting Boundaries

Yanushi enforces a strict separation of concerns between **domain modules** and the **accounting ledger**:

```
+-----------------------------------------------------------------------------------+
|                                DOMAIN LAYER                                       |
|  Property | RentableUnit | Party | Tenancy | RentTerm | Charge | ChargeWaiver     |
|  Receipt | Expense | SecurityDeposit | Transfer | CapitalAsset                    |
|  DepreciationEntry | OpeningBalance | SourceDocument | ImportedTransaction        |
|  - Encapsulates domain logic, lifecycles, validations, and user workflows.        |
|  - Manages domain state (e.g. voided_at, superseded_by_id, status).               |
+-----------------------------------------------------------------------------------+
                                         |
                                         | Emits Domain Events via Services
                                         v
+-----------------------------------------------------------------------------------+
|                              ACCOUNTING LAYER                                     |
|  Accounting::PostEntryService | Accounting::PostingBuilder | ReverseEntryService  |
|  - Validates dimension hierarchies, account ownership, and balanced sums.         |
|  - Enforces idempotency via (entity_id, source_type, source_id, event_type).      |
+-----------------------------------------------------------------------------------+
                                         |
                                         | Writes Immutable Ledger Rows
                                         v
+-----------------------------------------------------------------------------------+
|                              LEDGER STORAGE                                       |
|  Account | JournalEntry | Posting                                                 |
|  - Immutable, append-only database tables.                                        |
|  - before_update/before_destroy callbacks and DB triggers abort any mutation.     |
|  - DB constraints/triggers enforce balance, non-zero lines & valid types.         |
+-----------------------------------------------------------------------------------+
```

### Key Principles
- **Entity Ownership & URL-Scoped Workspace Boundary:** All ledger and domain root records (`Account`, `JournalEntry`, `Posting`, `Property`, `Party`, `Receipt`, `Expense`, `Transfer`, `CapitalAsset`, `OpeningBalance`, `SourceDocument`, `ImportedTransaction`) belong to an `Entity` rather than directly to a `User`. `User` access is granted through `Membership` (currently `owner`; additional roles are planned alongside membership management and invites). Active workspace requests are scoped in the URL path (`/e/:entity_id/...`), verified against the signed-in user's memberships in `resolve_current_entity`, and exposed via `Current.entity` / `Current.membership`, while `sessions.current_entity_id` updates on scoped GET requests and entity creation to track the user's last-used default entity for `GET /`. `Entity#timezone` is the single time zone source of truth across requests, rent charge generation, and statement ingestion. Ledger-backed entities are protected against losing their last owner (`Membership` and `User` `before_destroy` guards), and live inbox updates stream over a channel-private `EntityInboxChannel` stream with per-entity authorization and ActionCable disconnects on membership removal or session destruction.
- **Domain models never directly mutate ledger rows.** All ledger operations occur through dedicated domain services (`RentCharges::GenerateThroughService`, `Receipts::CreateService`, `Expenses::CreateService`, `SecurityDepositTransactions::ReceiveService`, etc.) delegating to `Accounting::PostEntryService`.
- **Ledger records are immutable.** `JournalEntry` and `Posting` tables lack `updated_at` columns and abort update/destroy operations at both the model layer (`before_update` / `before_destroy`) and PostgreSQL (`prevent_ledger_mutation()` trigger `BEFORE UPDATE OR DELETE`). Corrections are made solely by posting linked reversal entries.
- **Foreign Key Protection.** Postings have foreign keys to their dimension records (`properties`, `rentable_units`, `tenancies`, `parties`) with no `ON DELETE` action, so PostgreSQL refuses to delete a record that ledger history points to.
- **Balance & Integrity Enforcement.** Database check constraints enforce individual posting rules (non-zero `amount_cents` and valid account types), composite foreign keys on `postings` (`fk_postings_entity_account`, `fk_postings_entity_journal_entry` over `entity_id`) enforce cross-ledger isolation, a deferrable commit-time PostgreSQL constraint trigger (`check_journal_entry_balanced()`) enforces at least 2 postings and zero-sum balance on every `JournalEntry`, and `btree_gist` exclusion constraints (`excl_tenancies_non_overlapping_dates`, `excl_rent_terms_non_overlapping_dates`) prevent overlapping temporal intervals directly in PostgreSQL (`db/structure.sql`).
- **Accounting Period & Tax-Year Locking.** Each `Entity` carries an optional `books_closed_through` date backed by an audited `AccountingPeriodEvent` log (`close` / `reopen` actions with performer and reason). `Accounting::PostEntryService` and `Accounting::ReverseEntryService` reject new entries or reversals with `occurred_on <= books_closed_through` (`:period_closed`), and `PropertyTaxProfile` and `PropertyTaxReviewResolution` block mutations or deletions for closed tax years until the period is explicitly reopened.
- **Multiple Financial Accounts, Credit Cards & Internal Transfers.** `Account` records classify user-managed payment sources via `account_subtype` (`operating_cash`, `escrow_cash`, `credit_card`, plus `system`). `Receipt`, `Expense`, and cash `SecurityDepositTransaction` (`received`/`refunded`) post to their chosen `payment_account` (defaulting operating items to `Entity#default_operating_account` and deposits to `Entity#default_escrow_account`). `Transfer` models internal account movements (`transfer_posted`, `Dr to_account / Cr from_account`) excluded from Schedule E income/expenses, and `Accounting::EscrowCustodyQuery` verifies segregated escrow cash balances against `security_deposits_held`.

---

## 2. Debit/Credit Sign Convention

Yanushi represents double-entry amounts using signed 64-bit integers (`amount_cents`):

- **Debit (Dr):** Positive (`amount_cents > 0`)
- **Credit (Cr):** Negative (`amount_cents < 0`)

### Invariants
1. **Non-Zero Amounts:** Every posting must have a non-zero amount (`check_postings_amount_cents_nonzero`: `amount_cents <> 0`).
2. **Zero-Sum Balance:** Every `JournalEntry` must have at least 2 postings and balance exactly to zero (`sum(amount_cents) == 0`), validated by `Accounting::PostingBuilder` and enforced at commit time by PostgreSQL constraint triggers (`check_journal_entry_balanced()`).
3. **Natural Balances:** For user-facing display and financial reports, `Accounting::NaturalBalance` converts raw signed balances according to the account type:
   - **Asset:** Normal Debit (`+ = Dr`)
   - **Liability:** Normal Credit (`+ = Cr`)
   - **Equity:** Normal Credit (`+ = Cr`)
   - **Income:** Normal Credit (`+ = Cr`)
   - **Expense:** Normal Debit (`+ = Dr`)

---

## 3. Chart of Accounts

Every `Entity` is automatically provisioned with standard system accounts via `Accounting::ChartOfAccounts.ensure_for(entity)` upon entity creation:

| Account Key | Account Name | Account Type | Normal Balance | Purpose |
| :--- | :--- | :--- | :--- | :--- |
| `cash` | Cash | `asset` | Debit | Default operating account |
| `escrow_asset` | Lender Escrow | `asset` | Debit | Lender-held tax/insurance escrow balance funded by PITI payments and disbursed for property tax/insurance |
| `fixed_assets` | Fixed Assets | `asset` | Debit | Capitalized improvements and depreciable property basis |
| `accumulated_depreciation` | Accumulated Depreciation | `asset` | Credit (contra-asset) | Cumulative depreciation recorded on fixed assets |
| `tenant_receivable` | Tenant Receivable | `asset` | Debit | Outstanding tenant debts and charges |
| `security_deposits_held` | Security Deposits Held | `liability` | Credit | Custodial tenant security deposit liabilities |
| `mortgage_payable` | Mortgage Payable | `liability` | Credit | Loan principal reduced by mortgage principal split lines |
| `rental_income` | Rental Income | `income` | Credit | Scheduled and received rent |
| `late_fee_income` | Late Fee Income | `income` | Credit | Assessed tenant late fees |
| `reimbursement_income` | Reimbursement Income | `income` | Credit | Tenant-billed utility or repair reimbursements |
| `other_tenant_income` | Other Tenant Income | `income` | Credit | Miscellaneous tenant charges |
| `expense_advertising` | Advertising | `expense` | Debit | Marketing and leasing advertisements |
| `expense_auto_travel` | Auto and Travel | `expense` | Debit | Travel and vehicle expenses |
| `expense_cleaning_maintenance` | Cleaning and Maintenance | `expense` | Debit | Routine cleaning and maintenance |
| `expense_commissions` | Commissions | `expense` | Debit | Leasing and agent commissions |
| `expense_insurance` | Insurance | `expense` | Debit | Property and liability insurance |
| `expense_legal_professional` | Legal and Professional | `expense` | Debit | Legal, accounting, and professional fees |
| `expense_management` | Management | `expense` | Debit | Property management fees |
| `expense_mortgage_interest` | Mortgage Interest | `expense` | Debit | Mortgage interest paid to financial institutions |
| `expense_other_interest` | Other Interest | `expense` | Debit | Other interest on property loans/credit |
| `expense_repairs` | Repairs | `expense` | Debit | Property repairs and maintenance |
| `expense_supplies` | Supplies | `expense` | Debit | Office and property supplies |
| `expense_taxes` | Taxes | `expense` | Debit | Property and local real estate taxes |
| `expense_utilities` | Utilities | `expense` | Debit | Water, gas, electric, trash utilities |
| `expense_depreciation` | Depreciation Expense | `expense` | Debit | Annual Schedule E Line 18 depreciation expense (excluded from NOI) |
| `expense_other` | Other Expense | `expense` | Debit | Miscellaneous operating expenses |
| `opening_balance_equity` | Opening Balance Equity | `equity` | Credit | Initial account setup and historical balances |

Users can add their own bank and card accounts from the Accounts page: `operating_cash` and `escrow_cash` accounts are assets, and `credit_card` accounts are liabilities. They can rename or deactivate these accounts, along with `cash`. The other system accounts can't be edited, and there is no workflow for adding custom income or expense accounts.

---

## 4. Posting Rules for Domain Modules

### 4.1 Charges (`Charge`)
Charges represent obligations billed to a tenancy.

| Event Type | Debits (Dr) | Credits (Cr) | Dimensions |
| :--- | :--- | :--- | :--- |
| `charge_posted` (Rent) | `tenant_receivable` (+amount) | `rental_income` (-amount) | Tenancy, Unit, Property |
| `charge_posted` (Late Fee) | `tenant_receivable` (+amount) | `late_fee_income` (-amount) | Tenancy, Unit, Property |
| `charge_posted` (Reimbursement) | `tenant_receivable` (+amount) | `reimbursement_income` (-amount) | Tenancy, Unit, Property |
| `charge_posted` (Other) | `tenant_receivable` (+amount) | `other_tenant_income` (-amount) | Tenancy, Unit, Property |

- **Voiding & Corrections:** Voiding a charge reverses its original `charge_posted` journal entry through `Accounting::ReverseEntryService` (`event_type: "reversal"`). Correcting a charge atomically reverses the original entry, marks the old charge voided/superseded, and creates the replacement charge and journal entry in a single database transaction.

### 4.2 Receipts (`Receipt`)
Receipts represent cash payments received from tenants or third-party payers.

| Event Type | Debits (Dr) | Credits (Cr) | Dimensions |
| :--- | :--- | :--- | :--- |
| `receipt_posted` | Selected `payment_account` (`operating_cash` or `escrow_cash`, `cash` by default) (+amount) | `tenant_receivable` (-amount) | Tenancy, Unit, Property, Party |

### 4.3 Expenses (`Expense` & `ExpenseLine`)
Expenses represent vendor payments, PITI mortgage disbursements, escrow disbursements, and shared multi-property allocations backed by 1..N `ExpenseLine` rows whose positive `amount_cents` sum strictly to `expense.amount_cents`.

| Event Type | Debits (Dr) | Credits (Cr) | Dimensions |
| :--- | :--- | :--- | :--- |
| `expense_posted` (Standard / Split Line) | `expense_*` (`Expenses::AccountMap::LINE_MAPPING`), `mortgage_payable` (`mortgage_principal`), `escrow_asset` (`escrow_funding`) (+line amount) | Selected `payment_account` (`operating_cash`, `escrow_cash`, `credit_card`, or `escrow_asset` for lender escrow disbursements) (-property sum) | Per-line Property & optional Unit |

- **Mortgage PITI Splits:** A single monthly mortgage payment posts `Dr expense_mortgage_interest`, `Dr mortgage_payable` (principal), and `Dr escrow_asset` (escrow) against `Cr payment_account`. Only `expense_mortgage_interest` flows to Schedule E Line 12; principal and escrow funding stay on the balance sheet. When the lender later disburses property taxes or insurance, recording an expense with `payment_account = escrow_asset` posts `Dr expense_taxes` / `Dr expense_insurance`, `Cr escrow_asset` and hits Schedule E Lines 9/16 without double-counting operating cash outflow.
- **Multi-Property Splits:** Shared expenses emit one debit posting per line and one credit posting per distinct property so `PropertySummaryQuery`, `PropertyLedgerQuery`, and `ScheduleEQuery` attribute each property's exact share independently.
- **Reimbursement Generation:** When an expense is marked reimbursable, `Charges::CreateReimbursementService` creates an associated `Charge` linked to the source expense, capping reimbursements per property to that property's deductible `ExpenseLine` total.
- **Voiding & Corrections:** Voiding creates a reversal `JournalEntry`. Correcting an expense atomically reverses the original entry, marks the old expense superseded, and creates the replacement expense, lines, and journal entry in a single database transaction.

### 4.4 Capital Expenditures & Depreciation (`CapitalAsset` & `DepreciationEntry`)
Capital improvements (`capital_asset_acquired`) debit `fixed_assets` and credit the selected payment account on `placed_in_service_on`. Because CapEx hits an asset account rather than an expense account, it appears in cash flow without inflating Schedule E Line 14 repairs. Annual depreciation entries (`depreciation_posted`) debit `expense_depreciation` and credit `accumulated_depreciation`, feeding Schedule E Line 18 (`:depreciation_expense`) and Net Income while remaining excluded from Net Operating Income (NOI).

### 4.5 Security Deposits (`SecurityDepositTransaction`)
Security deposits are tracked as custodial liabilities, completely separated from rental revenue. Deposits received and refunded move through the selected `payment_account` (`operating_cash` or `escrow_cash`). It defaults to the first active escrow account, or to `cash` when there is none.

| Event Type | Debits (Dr) | Credits (Cr) | Dimensions |
| :--- | :--- | :--- | :--- |
| `deposit_received` | Selected `payment_account` (+amount) | `security_deposits_held` (-amount) | Tenancy, Unit, Property, Party |
| `deposit_refunded` | `security_deposits_held` (+amount) | Selected `payment_account` (-amount) | Tenancy, Unit, Property, Party |
| `deposit_applied` | `security_deposits_held` (+amount) | `tenant_receivable` (-amount) | Tenancy, Unit, Property |

### 4.6 Charge Forgiveness (`ChargeWaiver`)
Forgiveness cancels part or all of a posted charge without cash, such as a few cents a tenant came up short across split payments.

| Event Type | Debits (Dr) | Credits (Cr) | Dimensions |
| :--- | :--- | :--- | :--- |
| `charge_waived` | The charge's income account, e.g. `rental_income` (+amount) | `tenant_receivable` (-amount) | Tenancy, Unit, Property |

- **Ledger effect:** The tenancy balance drops by the forgiven amount, and the income account reads as billed minus forgiven.
- **Limits:** `ChargeWaivers::CreateService` locks the tenancy and the charge, then caps the amount at `Charge#remaining_credit_cents` (the charge less active deposit applications and earlier forgiveness) and at the lowest tenancy balance from the forgiveness date through today, so backdated forgiveness cannot create a tenant credit on any intervening date. Deposit applications lock the tenancy as well and count forgiveness against the same capacity.
- **Voiding:** `ChargeWaivers::VoidService` posts a reversal dated on the original forgiveness date. While a charge has active forgiveness, voiding or correcting the charge (or correcting the expense behind a reimbursement charge) is refused until the forgiveness is voided.
- **Full waivers:** Voiding a charge still reads as a full waiver in activity, for example "Rent Waived". Forgiveness is for part of a charge, or for what is left after payments.

### 4.7 Transfers (`Transfer`)
Transfers move money between the entity's own bank and card accounts, such as a credit card payment or funding escrow. They carry no property or tenancy dimensions and never reach Schedule E.

| Event Type | Debits (Dr) | Credits (Cr) | Dimensions |
| :--- | :--- | :--- | :--- |
| `transfer_posted` | `to_account` (+amount) | `from_account` (-amount) | None |

### 4.8 Opening Balances (`OpeningBalance`)
Opening balances carry history from before the books started into Yanushi, one account at a time. `opening_balance_equity` takes the other side and can't be targeted directly.

| Event Type | Debits (Dr) | Credits (Cr) | Dimensions |
| :--- | :--- | :--- | :--- |
| `opening_balance_posted` (`debit`) | Selected account (+amount) | `opening_balance_equity` (-amount) | Optional Property, Unit, Tenancy, Party |
| `opening_balance_posted` (`credit`) | `opening_balance_equity` (+amount) | Selected account (-amount) | Optional Property, Unit, Tenancy, Party |

- **Deposits already held:** A credit to `security_deposits_held` for a tenancy counts as held, so an imported deposit can be refunded or applied without recording a second receipt.
- **Tax effect:** Opening balances stay out of Schedule E, including those on expense accounts.
- **Corrections:** An opening balance can be voided but not corrected in place. Void it and add a new one.

---

## 5. Source-Event Idempotency

Yanushi enforces strict idempotency at the database and service layers:

1. **Composite Unique Index:** `idx_journal_entries_source_event` on `(entity_id, source_type, source_id, event_type)` ensures each domain event posts at most once.
2. **Payload Verification:** `Accounting::PostEntryService` checks if an entry already exists for the given source event:
   - If the existing entry's date, description, and postings match the request exactly, the existing entry is returned successfully (idempotent no-op).
   - If any of them differ, the service aborts with `:idempotency_conflict` to prevent silent corruption.
3. **Concurrency Protection:** Database uniqueness violations (`ActiveRecord::RecordNotUnique`) during concurrent execution are caught and resolved cleanly by fetching the committed entry.

---

## 6. Corrections and Reversals

In an append-only ledger, mistakes are corrected by reversing the original journal entry:

1. **Atomic Lineage Tracking:** `Accounting::ReverseEntryService` posts a new `JournalEntry` with `event_type: "reversal"` and `reversal_of_id` referencing the original entry.
2. **Single Reversal Constraint:** A partial unique index (`idx_journal_entries_single_reversal` where `reversal_of_id IS NOT NULL`) guarantees that an entry can be reversed at most once.
3. **Exact Inverse Postings:** The reversal entry duplicates all postings and dimension hierarchies from the original entry, exactly negating each `amount_cents` (`amount_cents * -1`).
4. **Reversal Invariants:**
   - Reversing a reversal is strictly prohibited (the service returns an `:invalid_reversal` failure).
   - A reversal can't be dated before the entry it reverses (`:invalid_date`).
   - Reversal entries must have a valid `reversal_of_id` (`validates :reversal_of_id, presence: true, if: -> { event_type == "reversal" }`).
   - Tax reporting derives tax treatment from the original entry's lineage rather than reviewing reversals independently.

---

## 7. Running-Account Semantics

Tenancies in Yanushi use a **ledger-backed running balance** model:

- **No Static Balance Columns:** `Tenancy` does not store a balance column or direct links between payments and individual rent charges.
- **Dynamic Balance Calculation:** A tenancy's current balance is the sum of all postings to `tenant_receivable` dimensioned to that `tenancy_id`:
  ```text
  Tenancy Balance = Sum of postings where account == "tenant_receivable" and tenancy_id == T
  ```
  - **Balance > 0:** The tenant owes money (outstanding balance).
  - **Balance = 0:** The tenant is fully settled.
  - **Balance < 0:** The tenant has an overpayment / credit.
- **Point-in-Time Queries:** `Accounting::TenancyBalanceQuery` computes the balance as of any date, and `Accounting::TenantReceivableActivityQuery` computes the opening, running, and closing balances over a date range.

---

## 8. Security Deposit Accounting

Security deposits represent tenant funds held in trust:

- **Liability Tracking:** Security deposits are credited to `security_deposits_held` (a liability), not income.
- **Custody Reconciliation:** A tenancy's security deposit balance is derived from postings against `security_deposits_held` for that tenancy.
- **Charge Settlement:** When a security deposit is applied to unpaid rent or damages, `deposit_applied` reduces `security_deposits_held` (Dr) and credits `tenant_receivable` (Cr), extinguishing the tenant's debt without cash movement.

---

## 9. Accounting vs. Schedule E Tax Reporting Basis

Yanushi cleanly decouples operational accounting from IRS tax reporting:

```
+------------------------------------+       +------------------------------------+
|       GENERAL LEDGER (GL)          |       |     SCHEDULE E TAX REPORTING       |
| - Accrual-oriented domain events   | ----> | - Cash-basis rental income (Line 3)|
| - Rent recognized when it is due   |       | - Standardized expense lines       |
| - Unpaid charges increase A/R      |       | - Explicit manual review workflows |
+------------------------------------+       +------------------------------------+
```

### Core Tax Reporting Primitives (`TaxReporting` Module)
- **`PropertyTaxProfile`:** Captures year-specific IRS Schedule E property type classifications (Codes 1–5, 7–8: Single-Family Residence, Multi-Family Residence, Vacation / Short-Term Rental, Commercial, Land, Self-Rental, Other) scoped by `(property_id, tax_year)`. Royalties (Code 6) are intentionally unsupported.
- **`ScheduleEAccountMap`:** Maps Chart of Accounts system expense keys to IRS Schedule E categories (Lines 5–19).
- **`ScheduleEQuery`:**
  - **Line 3 (Rents Received):** Sourced automatically from positive cash inflows from ordinary `Receipt` postings in the tax year. Charge forgiveness (`charge_waived`) is excluded. On cash basis, rent never received is not income, and it is not deductible either. In addition, otherwise-reviewable events (such as `deposit_applied` non-cash security deposit settlements or unrecognized income events) enter Line 3 only when granted an explicit `include_in_rents` tax review resolution by the user. Excludes unpaid rent charges, security deposit receipts, transfers, and opening balances.
  - **Reversals:** Reversal entries derive their tax treatment directly from the original entry's resolution lineage.
  - **Expense Lines:** Mapped expense postings aggregate into their corresponding Schedule E lines (Lines 5–19), except those from opening balances.
  - **Review Gating & Resolutions (`PropertyTaxReviewResolution`):**
    - Unrecognized financial events, security deposit applications (`deposit_applied`), and unmapped custom expenses require explicit user tax review.
    - Resolutions are property-scoped (`property_id`, `tax_year`, `journal_entry_id`) with options to `include_in_rents`, `map_to_schedule_e_category`, or `exclude`.
    - Entries with multiple distinct unmapped expense accounts for the same property strictly **fail closed** (zero tax effect, listed as unresolved review items, blocking PDF export until resolved).
  - **Line 19 Statement:** When the itemized "Other Expenses" don't fit on the form, `ScheduleEGenerator` attaches them as a paginated statement.

---

## 10. How to Safely Add a New Financial Event

When introducing a new financial event type into Yanushi, complete this architectural checklist:

1. **Domain Source:** What domain model owns the event? (Must be an `ApplicationRecord` with an `id`).
2. **Event Type Identifier:** Choose a descriptive snake_case `event_type` string (e.g. `utility_refund_posted`).
3. **Account Movements (Debits & Credits):**
   - Which accounts increase/decrease?
   - Verify that sum of all posting `amount_cents` equals zero.
4. **Posting Dimensions:**
   - Which dimensions are required? (`property_id`, `rentable_unit_id`, `tenancy_id`, `party_id`).
   - Validate dimension ownership hierarchy (`tenancy` -> `rentable_unit` -> `property`).
5. **Idempotency Strategy:**
   - Ensure the event is dispatched via `Accounting::PostEntryService` with `(entity_id, source_type, source_id, event_type)`.
6. **Reversal / Void Mechanics:**
   - Define how the event is cancelled (use `Accounting::ReverseEntryService`).
   - If accompanied by a replacement event, execute reversal and replacement within a single database transaction.
7. **Operational Reporting:**
   - Add a projection to `Accounting::ActivityProjector` if the event requires human-readable display in property or tenancy statements.
8. **Tax Reporting Semantics:**
   - Add classification in `TaxReporting::ScheduleEEventMap`, in both `classify_income_event` and `classify_reversal`.
   - If the event is non-taxable or operational only, map to `:excluded`.
   - If the event requires human classification, map to `:review_required`.
9. **Ingestion Integration:**
   - If the event can be imported from bank/payment documents, update `ImportedTransaction` and confirmation services.

