SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: btree_gist; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA public;


--
-- Name: EXTENSION btree_gist; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION btree_gist IS 'support for indexing common datatypes in GiST';


--
-- Name: check_journal_entry_balanced(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_journal_entry_balanced() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
  target_entry_id bigint;
  posting_count integer;
  posting_sum bigint;
BEGIN
  IF TG_TABLE_NAME = 'journal_entries' THEN
    target_entry_id := NEW.id;
  ELSE
    target_entry_id := NEW.journal_entry_id;
  END IF;

  SELECT COUNT(*), COALESCE(SUM(amount_cents), 0)
  INTO posting_count, posting_sum
  FROM postings
  WHERE journal_entry_id = target_entry_id;

  IF posting_count < 2 THEN
    RAISE EXCEPTION 'JournalEntry % must have at least 2 postings (found %)', target_entry_id, posting_count;
  END IF;

  IF posting_sum <> 0 THEN
    RAISE EXCEPTION 'JournalEntry % postings must balance to 0 (sum was %)', target_entry_id, posting_sum;
  END IF;

  RETURN NULL;
END;
$$;


--
-- Name: prevent_ledger_mutation(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.prevent_ledger_mutation() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  RAISE EXCEPTION 'Ledger table % is immutable (% not allowed)', TG_TABLE_NAME, TG_OP;
END;
$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: accounting_period_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.accounting_period_events (
    id bigint NOT NULL,
    entity_id bigint NOT NULL,
    performed_by_id bigint,
    action character varying NOT NULL,
    previous_closed_through date,
    closed_through date,
    reason text,
    created_at timestamp with time zone NOT NULL,
    CONSTRAINT check_accounting_period_events_action CHECK (((action)::text = ANY (ARRAY[('close'::character varying)::text, ('reopen'::character varying)::text])))
);


--
-- Name: accounting_period_events_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.accounting_period_events_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: accounting_period_events_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.accounting_period_events_id_seq OWNED BY public.accounting_period_events.id;


--
-- Name: accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.accounts (
    id bigint NOT NULL,
    account_type character varying NOT NULL,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    key character varying NOT NULL,
    name character varying NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    entity_id bigint NOT NULL,
    account_subtype character varying DEFAULT 'system'::character varying NOT NULL,
    institution_name character varying,
    last_four character varying,
    CONSTRAINT check_accounts_account_subtype CHECK (((account_subtype)::text = ANY (ARRAY[('system'::character varying)::text, ('operating_cash'::character varying)::text, ('escrow_cash'::character varying)::text, ('credit_card'::character varying)::text]))),
    CONSTRAINT check_accounts_account_type CHECK (((account_type)::text = ANY (ARRAY[('asset'::character varying)::text, ('liability'::character varying)::text, ('equity'::character varying)::text, ('income'::character varying)::text, ('expense'::character varying)::text]))),
    CONSTRAINT check_accounts_subtype_matches_type CHECK (((((account_subtype)::text = ANY (ARRAY[('operating_cash'::character varying)::text, ('escrow_cash'::character varying)::text])) AND ((account_type)::text = 'asset'::text)) OR (((account_subtype)::text = 'credit_card'::text) AND ((account_type)::text = 'liability'::text)) OR ((account_subtype)::text = 'system'::text)))
);


--
-- Name: accounts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.accounts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: accounts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.accounts_id_seq OWNED BY public.accounts.id;


--
-- Name: active_storage_attachments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_storage_attachments (
    id bigint NOT NULL,
    name character varying NOT NULL,
    record_type character varying NOT NULL,
    record_id bigint NOT NULL,
    blob_id bigint NOT NULL,
    created_at timestamp(6) with time zone NOT NULL
);


--
-- Name: active_storage_attachments_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.active_storage_attachments_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: active_storage_attachments_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.active_storage_attachments_id_seq OWNED BY public.active_storage_attachments.id;


--
-- Name: active_storage_blobs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_storage_blobs (
    id bigint NOT NULL,
    key character varying NOT NULL,
    filename character varying NOT NULL,
    content_type character varying,
    metadata text,
    service_name character varying NOT NULL,
    byte_size bigint NOT NULL,
    checksum character varying,
    created_at timestamp(6) with time zone NOT NULL
);


--
-- Name: active_storage_blobs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.active_storage_blobs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: active_storage_blobs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.active_storage_blobs_id_seq OWNED BY public.active_storage_blobs.id;


--
-- Name: active_storage_variant_records; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_storage_variant_records (
    id bigint NOT NULL,
    blob_id bigint NOT NULL,
    variation_digest character varying NOT NULL
);


--
-- Name: active_storage_variant_records_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.active_storage_variant_records_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: active_storage_variant_records_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.active_storage_variant_records_id_seq OWNED BY public.active_storage_variant_records.id;


--
-- Name: ar_internal_metadata; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ar_internal_metadata (
    key character varying NOT NULL,
    value character varying,
    created_at timestamp(6) with time zone NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL
);


--
-- Name: capital_assets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.capital_assets (
    id bigint NOT NULL,
    entity_id bigint NOT NULL,
    property_id bigint NOT NULL,
    rentable_unit_id bigint,
    payment_account_id bigint NOT NULL,
    description character varying NOT NULL,
    asset_class character varying NOT NULL,
    placed_in_service_on date NOT NULL,
    disposed_on date,
    cost_cents bigint NOT NULL,
    land_basis_cents bigint DEFAULT 0 NOT NULL,
    depreciable_basis_cents bigint NOT NULL,
    recovery_years_tenths integer NOT NULL,
    vendor_name character varying,
    external_reference character varying,
    posted_at timestamp(6) with time zone,
    voided_at timestamp(6) with time zone,
    superseded_by_id bigint,
    created_at timestamp(6) with time zone NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    CONSTRAINT capital_assets_asset_class_valid CHECK (((asset_class)::text = ANY (ARRAY[('residential_building'::character varying)::text, ('commercial_building'::character varying)::text, ('land_improvement'::character varying)::text, ('appliance_equipment'::character varying)::text, ('furniture_fixtures'::character varying)::text, ('other'::character varying)::text]))),
    CONSTRAINT capital_assets_cost_cents_positive CHECK ((cost_cents > 0)),
    CONSTRAINT capital_assets_depreciable_basis_valid CHECK (((depreciable_basis_cents >= 0) AND (depreciable_basis_cents <= cost_cents))),
    CONSTRAINT capital_assets_land_basis_nonnegative CHECK ((land_basis_cents >= 0)),
    CONSTRAINT capital_assets_recovery_years_positive CHECK ((recovery_years_tenths > 0))
);


--
-- Name: capital_assets_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.capital_assets_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: capital_assets_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.capital_assets_id_seq OWNED BY public.capital_assets.id;


--
-- Name: charge_waivers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.charge_waivers (
    id bigint NOT NULL,
    charge_id bigint NOT NULL,
    amount_cents bigint NOT NULL,
    occurred_on date NOT NULL,
    memo text,
    posted_at timestamp(6) with time zone,
    voided_at timestamp(6) with time zone,
    created_at timestamp(6) with time zone NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    CONSTRAINT charge_waivers_amount_cents_positive CHECK ((amount_cents > 0))
);


--
-- Name: charge_waivers_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.charge_waivers_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: charge_waivers_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.charge_waivers_id_seq OWNED BY public.charge_waivers.id;


--
-- Name: charges; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.charges (
    id bigint NOT NULL,
    amount_cents bigint NOT NULL,
    charge_date date NOT NULL,
    charge_kind character varying NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    description character varying,
    due_on date NOT NULL,
    posted_at timestamp(6) with time zone,
    rent_term_id bigint,
    service_period_end date,
    service_period_start date,
    source_expense_id bigint,
    superseded_by_id bigint,
    tenancy_id bigint NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    voided_at timestamp(6) with time zone,
    CONSTRAINT charges_amount_cents_positive CHECK ((amount_cents > 0)),
    CONSTRAINT charges_charge_kind_valid CHECK (((charge_kind)::text = ANY (ARRAY[('rent'::character varying)::text, ('late_fee'::character varying)::text, ('reimbursement'::character varying)::text, ('other'::character varying)::text]))),
    CONSTRAINT charges_service_period_valid CHECK (((service_period_end IS NULL) OR (service_period_start IS NULL) OR (service_period_end >= service_period_start)))
);


--
-- Name: charges_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.charges_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: charges_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.charges_id_seq OWNED BY public.charges.id;


--
-- Name: depreciation_entries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.depreciation_entries (
    id bigint NOT NULL,
    entity_id bigint NOT NULL,
    capital_asset_id bigint NOT NULL,
    tax_year integer NOT NULL,
    amount_cents bigint NOT NULL,
    occurred_on date NOT NULL,
    memo character varying,
    posted_at timestamp(6) with time zone,
    voided_at timestamp(6) with time zone,
    superseded_by_id bigint,
    created_at timestamp(6) with time zone NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    CONSTRAINT depreciation_entries_amount_cents_positive CHECK ((amount_cents > 0)),
    CONSTRAINT depreciation_entries_tax_year_valid CHECK (((tax_year >= 1900) AND (tax_year <= 2200)))
);


--
-- Name: depreciation_entries_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.depreciation_entries_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: depreciation_entries_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.depreciation_entries_id_seq OWNED BY public.depreciation_entries.id;


--
-- Name: document_attachments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.document_attachments (
    id bigint NOT NULL,
    entity_id bigint NOT NULL,
    attachable_type character varying NOT NULL,
    attachable_id bigint NOT NULL,
    category character varying DEFAULT 'other'::character varying NOT NULL,
    description character varying,
    tax_year integer,
    filename character varying NOT NULL,
    content_type character varying NOT NULL,
    byte_size bigint NOT NULL,
    sha256 character varying NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    CONSTRAINT chk_document_attachments_attachable_type CHECK (((attachable_type)::text = ANY (ARRAY[('Expense'::character varying)::text, ('Tenancy'::character varying)::text, ('Property'::character varying)::text]))),
    CONSTRAINT chk_document_attachments_byte_size_positive CHECK ((byte_size > 0)),
    CONSTRAINT chk_document_attachments_category CHECK (((category)::text = ANY (ARRAY[('receipt'::character varying)::text, ('invoice'::character varying)::text, ('lease_agreement'::character varying)::text, ('lease_addendum'::character varying)::text, ('insurance_policy'::character varying)::text, ('tax_bill'::character varying)::text, ('form_1098'::character varying)::text, ('other'::character varying)::text]))),
    CONSTRAINT chk_document_attachments_tax_year_range CHECK (((tax_year IS NULL) OR ((tax_year >= 1900) AND (tax_year <= 2200))))
);


--
-- Name: document_attachments_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.document_attachments_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: document_attachments_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.document_attachments_id_seq OWNED BY public.document_attachments.id;


--
-- Name: entities; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.entities (
    id bigint NOT NULL,
    name character varying NOT NULL,
    entity_type character varying DEFAULT 'individual'::character varying NOT NULL,
    timezone character varying DEFAULT 'UTC'::character varying NOT NULL,
    inbox_revision bigint DEFAULT 0 NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    books_closed_through date,
    CONSTRAINT check_entities_entity_type CHECK (((entity_type)::text = ANY (ARRAY[('individual'::character varying)::text, ('llc'::character varying)::text, ('partnership'::character varying)::text, ('trust'::character varying)::text, ('corporation'::character varying)::text, ('other'::character varying)::text])))
);


--
-- Name: entities_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.entities_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: entities_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.entities_id_seq OWNED BY public.entities.id;


--
-- Name: expense_lines; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.expense_lines (
    id bigint NOT NULL,
    expense_id bigint NOT NULL,
    property_id bigint NOT NULL,
    rentable_unit_id bigint,
    line_kind character varying NOT NULL,
    amount_cents bigint NOT NULL,
    memo character varying,
    "position" integer DEFAULT 0 NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    CONSTRAINT expense_lines_amount_cents_positive CHECK ((amount_cents > 0)),
    CONSTRAINT expense_lines_line_kind_valid CHECK (((line_kind)::text = ANY (ARRAY[('advertising'::character varying)::text, ('auto_and_travel'::character varying)::text, ('cleaning_and_maintenance'::character varying)::text, ('commissions'::character varying)::text, ('insurance'::character varying)::text, ('legal_and_professional'::character varying)::text, ('management'::character varying)::text, ('mortgage_interest'::character varying)::text, ('other_interest'::character varying)::text, ('repairs'::character varying)::text, ('supplies'::character varying)::text, ('taxes'::character varying)::text, ('utilities'::character varying)::text, ('other'::character varying)::text, ('mortgage_principal'::character varying)::text, ('escrow_funding'::character varying)::text])))
);


--
-- Name: expense_lines_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.expense_lines_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: expense_lines_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.expense_lines_id_seq OWNED BY public.expense_lines.id;


--
-- Name: expenses; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.expenses (
    id bigint NOT NULL,
    amount_cents bigint NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    description character varying,
    expense_kind character varying,
    external_reference character varying,
    paid_on date NOT NULL,
    posted_at timestamp(6) with time zone,
    property_id bigint,
    rentable_unit_id bigint,
    superseded_by_id bigint,
    updated_at timestamp(6) with time zone NOT NULL,
    vendor_name character varying,
    voided_at timestamp(6) with time zone,
    payment_account_id bigint NOT NULL,
    entity_id bigint NOT NULL,
    CONSTRAINT expenses_amount_cents_positive CHECK ((amount_cents > 0)),
    CONSTRAINT expenses_expense_kind_valid CHECK (((expense_kind)::text = ANY (ARRAY[('advertising'::character varying)::text, ('auto_and_travel'::character varying)::text, ('cleaning_and_maintenance'::character varying)::text, ('commissions'::character varying)::text, ('insurance'::character varying)::text, ('legal_and_professional'::character varying)::text, ('management'::character varying)::text, ('mortgage_interest'::character varying)::text, ('other_interest'::character varying)::text, ('repairs'::character varying)::text, ('supplies'::character varying)::text, ('taxes'::character varying)::text, ('utilities'::character varying)::text, ('other'::character varying)::text])))
);


--
-- Name: expenses_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.expenses_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: expenses_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.expenses_id_seq OWNED BY public.expenses.id;


--
-- Name: imported_transactions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.imported_transactions (
    id bigint NOT NULL,
    amount_cents bigint,
    confirmed_source_id bigint,
    confirmed_source_type character varying,
    created_at timestamp(6) with time zone NOT NULL,
    error_message text,
    external_reference character varying,
    lock_version integer DEFAULT 0 NOT NULL,
    matched_party_id bigint,
    matched_tenancy_id bigint,
    occurred_on date,
    payer_name character varying,
    payer_username character varying,
    payment_method character varying,
    raw_text text,
    source character varying NOT NULL,
    source_document_id bigint NOT NULL,
    status character varying DEFAULT 'pending'::character varying NOT NULL,
    transaction_kind character varying DEFAULT 'unknown'::character varying NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    entity_id bigint NOT NULL,
    direction character varying DEFAULT 'inflow'::character varying NOT NULL,
    matched_property_id bigint,
    matched_rentable_unit_id bigint,
    payment_account_id bigint,
    counterparty_account_id bigint,
    suggested_expense_kind character varying,
    vendor_name character varying,
    description character varying,
    dismissed_at timestamp(6) with time zone,
    CONSTRAINT chk_imported_transactions_direction CHECK (((direction)::text = ANY (ARRAY[('inflow'::character varying)::text, ('outflow'::character varying)::text]))),
    CONSTRAINT imported_transactions_amount_cents_check CHECK (((amount_cents IS NULL) OR (amount_cents > 0))),
    CONSTRAINT imported_transactions_confirmed_source_check CHECK (((((status)::text = 'confirmed'::text) AND ((confirmed_source_type)::text = ANY (ARRAY[('Receipt'::character varying)::text, ('SecurityDepositTransaction'::character varying)::text, ('Expense'::character varying)::text, ('Transfer'::character varying)::text])) AND (confirmed_source_id IS NOT NULL)) OR (((status)::text <> 'confirmed'::text) AND (confirmed_source_type IS NULL) AND (confirmed_source_id IS NULL)))),
    CONSTRAINT imported_transactions_kind_check CHECK (((transaction_kind)::text = ANY (ARRAY[('unknown'::character varying)::text, ('tenant_receipt'::character varying)::text, ('security_deposit'::character varying)::text, ('security_deposit_received'::character varying)::text, ('security_deposit_refunded'::character varying)::text, ('expense'::character varying)::text, ('transfer'::character varying)::text, ('ignored'::character varying)::text]))),
    CONSTRAINT imported_transactions_status_check CHECK (((status)::text = ANY (ARRAY[('pending'::character varying)::text, ('matched'::character varying)::text, ('unmatched'::character varying)::text, ('ambiguous'::character varying)::text, ('confirmed'::character varying)::text, ('failed'::character varying)::text, ('ignored'::character varying)::text])))
);


--
-- Name: imported_transactions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.imported_transactions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: imported_transactions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.imported_transactions_id_seq OWNED BY public.imported_transactions.id;


--
-- Name: journal_entries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.journal_entries (
    id bigint NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    description character varying,
    event_type character varying NOT NULL,
    occurred_on date NOT NULL,
    posted_at timestamp(6) with time zone NOT NULL,
    reversal_of_id bigint,
    source_id bigint NOT NULL,
    source_type character varying NOT NULL,
    entity_id bigint NOT NULL,
    CONSTRAINT check_journal_entries_source_id_positive CHECK ((source_id > 0))
);


--
-- Name: journal_entries_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.journal_entries_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: journal_entries_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.journal_entries_id_seq OWNED BY public.journal_entries.id;


--
-- Name: memberships; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.memberships (
    id bigint NOT NULL,
    user_id bigint NOT NULL,
    entity_id bigint NOT NULL,
    role character varying NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    CONSTRAINT check_memberships_role CHECK (((role)::text = ANY (ARRAY[('owner'::character varying)::text])))
);


--
-- Name: memberships_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.memberships_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: memberships_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.memberships_id_seq OWNED BY public.memberships.id;


--
-- Name: opening_balances; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.opening_balances (
    id bigint NOT NULL,
    entity_id bigint NOT NULL,
    account_id bigint NOT NULL,
    direction character varying NOT NULL,
    amount_cents bigint NOT NULL,
    occurred_on date NOT NULL,
    property_id bigint,
    rentable_unit_id bigint,
    tenancy_id bigint,
    party_id bigint,
    memo character varying,
    posted_at timestamp(6) with time zone,
    voided_at timestamp(6) with time zone,
    created_at timestamp(6) with time zone NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    CONSTRAINT chk_opening_balances_amount_positive CHECK ((amount_cents > 0)),
    CONSTRAINT chk_opening_balances_direction CHECK (((direction)::text = ANY (ARRAY[('debit'::character varying)::text, ('credit'::character varying)::text])))
);


--
-- Name: opening_balances_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.opening_balances_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: opening_balances_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.opening_balances_id_seq OWNED BY public.opening_balances.id;


--
-- Name: parties; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.parties (
    id bigint NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    display_name character varying NOT NULL,
    email_address character varying,
    mailing_address character varying,
    party_type character varying NOT NULL,
    phone_number character varying,
    updated_at timestamp(6) with time zone NOT NULL,
    entity_id bigint NOT NULL
);


--
-- Name: parties_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.parties_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: parties_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.parties_id_seq OWNED BY public.parties.id;


--
-- Name: party_aliases; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.party_aliases (
    id bigint NOT NULL,
    alias_name character varying NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    party_id bigint NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL
);


--
-- Name: party_aliases_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.party_aliases_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: party_aliases_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.party_aliases_id_seq OWNED BY public.party_aliases.id;


--
-- Name: postings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.postings (
    id bigint NOT NULL,
    account_id bigint NOT NULL,
    amount_cents bigint NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    journal_entry_id bigint NOT NULL,
    memo character varying,
    party_id bigint,
    property_id bigint,
    rentable_unit_id bigint,
    tenancy_id bigint,
    entity_id bigint NOT NULL,
    CONSTRAINT check_postings_amount_cents_nonzero CHECK ((amount_cents <> 0))
);


--
-- Name: postings_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.postings_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: postings_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.postings_id_seq OWNED BY public.postings.id;


--
-- Name: properties; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.properties (
    id bigint NOT NULL,
    address character varying NOT NULL,
    asset_type character varying NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    square_footage integer,
    updated_at timestamp(6) with time zone NOT NULL,
    entity_id bigint NOT NULL
);


--
-- Name: properties_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.properties_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: properties_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.properties_id_seq OWNED BY public.properties.id;


--
-- Name: property_tax_profiles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.property_tax_profiles (
    id bigint NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    other_description character varying,
    property_id bigint NOT NULL,
    schedule_e_property_type character varying NOT NULL,
    tax_year integer NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    fair_rental_days integer,
    personal_use_days integer,
    qjv boolean DEFAULT false NOT NULL,
    CONSTRAINT check_property_tax_profiles_tax_year_range CHECK (((tax_year >= 1901) AND (tax_year <= 2099))),
    CONSTRAINT chk_property_tax_profiles_fair_rental_days_range CHECK (((fair_rental_days IS NULL) OR ((fair_rental_days >= 0) AND (fair_rental_days <= 366)))),
    CONSTRAINT chk_property_tax_profiles_personal_use_days_range CHECK (((personal_use_days IS NULL) OR ((personal_use_days >= 0) AND (personal_use_days <= 366))))
);


--
-- Name: property_tax_profiles_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.property_tax_profiles_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: property_tax_profiles_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.property_tax_profiles_id_seq OWNED BY public.property_tax_profiles.id;


--
-- Name: property_tax_review_resolutions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.property_tax_review_resolutions (
    id bigint NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    journal_entry_id bigint NOT NULL,
    notes text,
    property_id bigint NOT NULL,
    schedule_e_category character varying,
    tax_year integer NOT NULL,
    treatment character varying NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL
);


--
-- Name: property_tax_review_resolutions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.property_tax_review_resolutions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: property_tax_review_resolutions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.property_tax_review_resolutions_id_seq OWNED BY public.property_tax_review_resolutions.id;


--
-- Name: receipts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.receipts (
    id bigint NOT NULL,
    amount_cents bigint NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    external_reference character varying,
    memo text,
    payer_party_id bigint NOT NULL,
    payment_method character varying NOT NULL,
    posted_at timestamp(6) with time zone,
    received_on date NOT NULL,
    superseded_by_id bigint,
    tenancy_id bigint NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    voided_at timestamp(6) with time zone,
    entity_id bigint NOT NULL,
    payment_account_id bigint NOT NULL,
    CONSTRAINT receipts_amount_cents_positive CHECK ((amount_cents > 0))
);


--
-- Name: receipts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.receipts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: receipts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.receipts_id_seq OWNED BY public.receipts.id;


--
-- Name: rent_terms; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rent_terms (
    id bigint NOT NULL,
    amount_cents bigint NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    due_day integer DEFAULT 1 NOT NULL,
    effective_from date NOT NULL,
    effective_until date,
    frequency character varying DEFAULT 'monthly'::character varying NOT NULL,
    tenancy_id bigint NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    proration_method character varying DEFAULT 'none'::character varying NOT NULL,
    CONSTRAINT check_rent_terms_date_order CHECK (((effective_until IS NULL) OR (effective_until >= effective_from))),
    CONSTRAINT chk_rent_terms_proration_method CHECK (((proration_method)::text = ANY (ARRAY[('none'::character varying)::text, ('actual_days'::character varying)::text, ('thirty_day'::character varying)::text])))
);


--
-- Name: rent_terms_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.rent_terms_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: rent_terms_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.rent_terms_id_seq OWNED BY public.rent_terms.id;


--
-- Name: rentable_units; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rentable_units (
    id bigint NOT NULL,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    name character varying NOT NULL,
    property_id bigint NOT NULL,
    square_footage integer,
    unit_identifier character varying,
    updated_at timestamp(6) with time zone NOT NULL
);


--
-- Name: rentable_units_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.rentable_units_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: rentable_units_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.rentable_units_id_seq OWNED BY public.rentable_units.id;


--
-- Name: schema_migrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.schema_migrations (
    version character varying NOT NULL
);


--
-- Name: security_deposit_transactions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.security_deposit_transactions (
    id bigint NOT NULL,
    amount_cents bigint NOT NULL,
    charge_id bigint,
    created_at timestamp(6) with time zone NOT NULL,
    external_reference character varying,
    memo text,
    occurred_on date NOT NULL,
    party_id bigint,
    posted_at timestamp(6) with time zone,
    security_deposit_id bigint NOT NULL,
    superseded_by_id bigint,
    transaction_kind character varying NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    voided_at timestamp(6) with time zone,
    payment_account_id bigint,
    CONSTRAINT security_deposit_transactions_amount_cents_positive CHECK ((amount_cents > 0)),
    CONSTRAINT security_deposit_transactions_kind_check CHECK (((transaction_kind)::text = ANY (ARRAY[('received'::character varying)::text, ('refunded'::character varying)::text, ('applied'::character varying)::text])))
);


--
-- Name: security_deposit_transactions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.security_deposit_transactions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: security_deposit_transactions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.security_deposit_transactions_id_seq OWNED BY public.security_deposit_transactions.id;


--
-- Name: security_deposits; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.security_deposits (
    id bigint NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    due_on date NOT NULL,
    required_amount_cents bigint NOT NULL,
    tenancy_id bigint NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    CONSTRAINT security_deposits_required_amount_cents_positive CHECK ((required_amount_cents > 0))
);


--
-- Name: security_deposits_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.security_deposits_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: security_deposits_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.security_deposits_id_seq OWNED BY public.security_deposits.id;


--
-- Name: sessions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sessions (
    id bigint NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    ip_address character varying,
    updated_at timestamp(6) with time zone NOT NULL,
    user_agent character varying,
    user_id bigint NOT NULL,
    expires_at timestamp(6) with time zone NOT NULL,
    last_active_at timestamp(6) with time zone NOT NULL,
    current_entity_id bigint
);


--
-- Name: sessions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sessions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sessions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.sessions_id_seq OWNED BY public.sessions.id;


--
-- Name: source_documents; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.source_documents (
    id bigint NOT NULL,
    attachment_content_type character varying,
    attachment_filename character varying,
    attachment_sha256 character varying NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    document_type character varying DEFAULT 'unknown'::character varying NOT NULL,
    error_message text,
    status character varying DEFAULT 'processing'::character varying NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    entity_id bigint NOT NULL,
    payment_account_id bigint
);


--
-- Name: source_documents_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.source_documents_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: source_documents_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.source_documents_id_seq OWNED BY public.source_documents.id;


--
-- Name: tenancies; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tenancies (
    id bigint NOT NULL,
    agreement_type character varying NOT NULL,
    commencement_date date NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    late_period_days integer DEFAULT 0 NOT NULL,
    rentable_unit_id bigint NOT NULL,
    termination_date date,
    updated_at timestamp(6) with time zone NOT NULL,
    billing_start_date date,
    CONSTRAINT check_tenancies_date_order CHECK (((termination_date IS NULL) OR (termination_date >= commencement_date))),
    CONSTRAINT chk_tenancies_billing_start_after_commencement CHECK (((billing_start_date IS NULL) OR (billing_start_date >= commencement_date))),
    CONSTRAINT chk_tenancies_billing_start_before_termination CHECK (((billing_start_date IS NULL) OR (termination_date IS NULL) OR (billing_start_date <= termination_date)))
);


--
-- Name: tenancies_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.tenancies_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: tenancies_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.tenancies_id_seq OWNED BY public.tenancies.id;


--
-- Name: tenancy_parties; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tenancy_parties (
    id bigint NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    effective_from date NOT NULL,
    effective_until date,
    party_id bigint NOT NULL,
    role character varying NOT NULL,
    tenancy_id bigint NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL
);


--
-- Name: tenancy_parties_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.tenancy_parties_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: tenancy_parties_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.tenancy_parties_id_seq OWNED BY public.tenancy_parties.id;


--
-- Name: tenant_portal_accesses; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tenant_portal_accesses (
    id bigint NOT NULL,
    entity_id bigint NOT NULL,
    party_id bigint NOT NULL,
    user_id bigint,
    invited_by_user_id bigint,
    invited_email character varying NOT NULL,
    token_digest character varying,
    invited_at timestamp(6) with time zone NOT NULL,
    expires_at timestamp(6) with time zone NOT NULL,
    accepted_at timestamp(6) with time zone,
    revoked_at timestamp(6) with time zone,
    created_at timestamp(6) with time zone NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL,
    CONSTRAINT chk_tenant_portal_accesses_accepted_clears_token CHECK (((accepted_at IS NULL) OR (token_digest IS NULL))),
    CONSTRAINT chk_tenant_portal_accesses_accepted_has_user CHECK (((accepted_at IS NULL) OR (user_id IS NOT NULL))),
    CONSTRAINT chk_tenant_portal_accesses_expires_after_invited CHECK ((expires_at > invited_at)),
    CONSTRAINT chk_tenant_portal_accesses_revoked_clears_token CHECK (((revoked_at IS NULL) OR (token_digest IS NULL)))
);


--
-- Name: tenant_portal_accesses_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.tenant_portal_accesses_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: tenant_portal_accesses_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.tenant_portal_accesses_id_seq OWNED BY public.tenant_portal_accesses.id;


--
-- Name: transfers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.transfers (
    id bigint NOT NULL,
    entity_id bigint NOT NULL,
    from_account_id bigint NOT NULL,
    to_account_id bigint NOT NULL,
    amount_cents bigint NOT NULL,
    occurred_on date NOT NULL,
    memo text,
    external_reference character varying,
    posted_at timestamp with time zone,
    voided_at timestamp with time zone,
    superseded_by_id bigint,
    created_at timestamp with time zone NOT NULL,
    updated_at timestamp with time zone NOT NULL,
    CONSTRAINT check_transfers_amount_positive CHECK ((amount_cents > 0)),
    CONSTRAINT check_transfers_distinct_accounts CHECK ((from_account_id <> to_account_id))
);


--
-- Name: transfers_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.transfers_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: transfers_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.transfers_id_seq OWNED BY public.transfers.id;


--
-- Name: users; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.users (
    id bigint NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    email character varying NOT NULL,
    password_digest character varying NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL
);


--
-- Name: users_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.users_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: users_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.users_id_seq OWNED BY public.users.id;


--
-- Name: vendor_rules; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.vendor_rules (
    id bigint NOT NULL,
    entity_id bigint NOT NULL,
    match_pattern character varying NOT NULL,
    vendor_name character varying,
    property_id bigint,
    rentable_unit_id bigint,
    expense_kind character varying NOT NULL,
    created_at timestamp(6) with time zone NOT NULL,
    updated_at timestamp(6) with time zone NOT NULL
);


--
-- Name: vendor_rules_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.vendor_rules_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: vendor_rules_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.vendor_rules_id_seq OWNED BY public.vendor_rules.id;


--
-- Name: accounting_period_events id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounting_period_events ALTER COLUMN id SET DEFAULT nextval('public.accounting_period_events_id_seq'::regclass);


--
-- Name: accounts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts ALTER COLUMN id SET DEFAULT nextval('public.accounts_id_seq'::regclass);


--
-- Name: active_storage_attachments id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_attachments ALTER COLUMN id SET DEFAULT nextval('public.active_storage_attachments_id_seq'::regclass);


--
-- Name: active_storage_blobs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_blobs ALTER COLUMN id SET DEFAULT nextval('public.active_storage_blobs_id_seq'::regclass);


--
-- Name: active_storage_variant_records id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_variant_records ALTER COLUMN id SET DEFAULT nextval('public.active_storage_variant_records_id_seq'::regclass);


--
-- Name: capital_assets id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.capital_assets ALTER COLUMN id SET DEFAULT nextval('public.capital_assets_id_seq'::regclass);


--
-- Name: charge_waivers id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.charge_waivers ALTER COLUMN id SET DEFAULT nextval('public.charge_waivers_id_seq'::regclass);


--
-- Name: charges id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.charges ALTER COLUMN id SET DEFAULT nextval('public.charges_id_seq'::regclass);


--
-- Name: depreciation_entries id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.depreciation_entries ALTER COLUMN id SET DEFAULT nextval('public.depreciation_entries_id_seq'::regclass);


--
-- Name: document_attachments id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.document_attachments ALTER COLUMN id SET DEFAULT nextval('public.document_attachments_id_seq'::regclass);


--
-- Name: entities id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entities ALTER COLUMN id SET DEFAULT nextval('public.entities_id_seq'::regclass);


--
-- Name: expense_lines id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expense_lines ALTER COLUMN id SET DEFAULT nextval('public.expense_lines_id_seq'::regclass);


--
-- Name: expenses id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expenses ALTER COLUMN id SET DEFAULT nextval('public.expenses_id_seq'::regclass);


--
-- Name: imported_transactions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.imported_transactions ALTER COLUMN id SET DEFAULT nextval('public.imported_transactions_id_seq'::regclass);


--
-- Name: journal_entries id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_entries ALTER COLUMN id SET DEFAULT nextval('public.journal_entries_id_seq'::regclass);


--
-- Name: memberships id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.memberships ALTER COLUMN id SET DEFAULT nextval('public.memberships_id_seq'::regclass);


--
-- Name: opening_balances id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.opening_balances ALTER COLUMN id SET DEFAULT nextval('public.opening_balances_id_seq'::regclass);


--
-- Name: parties id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.parties ALTER COLUMN id SET DEFAULT nextval('public.parties_id_seq'::regclass);


--
-- Name: party_aliases id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.party_aliases ALTER COLUMN id SET DEFAULT nextval('public.party_aliases_id_seq'::regclass);


--
-- Name: postings id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.postings ALTER COLUMN id SET DEFAULT nextval('public.postings_id_seq'::regclass);


--
-- Name: properties id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.properties ALTER COLUMN id SET DEFAULT nextval('public.properties_id_seq'::regclass);


--
-- Name: property_tax_profiles id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.property_tax_profiles ALTER COLUMN id SET DEFAULT nextval('public.property_tax_profiles_id_seq'::regclass);


--
-- Name: property_tax_review_resolutions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.property_tax_review_resolutions ALTER COLUMN id SET DEFAULT nextval('public.property_tax_review_resolutions_id_seq'::regclass);


--
-- Name: receipts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.receipts ALTER COLUMN id SET DEFAULT nextval('public.receipts_id_seq'::regclass);


--
-- Name: rent_terms id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rent_terms ALTER COLUMN id SET DEFAULT nextval('public.rent_terms_id_seq'::regclass);


--
-- Name: rentable_units id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rentable_units ALTER COLUMN id SET DEFAULT nextval('public.rentable_units_id_seq'::regclass);


--
-- Name: security_deposit_transactions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_deposit_transactions ALTER COLUMN id SET DEFAULT nextval('public.security_deposit_transactions_id_seq'::regclass);


--
-- Name: security_deposits id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_deposits ALTER COLUMN id SET DEFAULT nextval('public.security_deposits_id_seq'::regclass);


--
-- Name: sessions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions ALTER COLUMN id SET DEFAULT nextval('public.sessions_id_seq'::regclass);


--
-- Name: source_documents id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.source_documents ALTER COLUMN id SET DEFAULT nextval('public.source_documents_id_seq'::regclass);


--
-- Name: tenancies id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tenancies ALTER COLUMN id SET DEFAULT nextval('public.tenancies_id_seq'::regclass);


--
-- Name: tenancy_parties id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tenancy_parties ALTER COLUMN id SET DEFAULT nextval('public.tenancy_parties_id_seq'::regclass);


--
-- Name: tenant_portal_accesses id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tenant_portal_accesses ALTER COLUMN id SET DEFAULT nextval('public.tenant_portal_accesses_id_seq'::regclass);


--
-- Name: transfers id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transfers ALTER COLUMN id SET DEFAULT nextval('public.transfers_id_seq'::regclass);


--
-- Name: users id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users ALTER COLUMN id SET DEFAULT nextval('public.users_id_seq'::regclass);


--
-- Name: vendor_rules id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_rules ALTER COLUMN id SET DEFAULT nextval('public.vendor_rules_id_seq'::regclass);


--
-- Name: accounting_period_events accounting_period_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounting_period_events
    ADD CONSTRAINT accounting_period_events_pkey PRIMARY KEY (id);


--
-- Name: accounts accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_pkey PRIMARY KEY (id);


--
-- Name: active_storage_attachments active_storage_attachments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_attachments
    ADD CONSTRAINT active_storage_attachments_pkey PRIMARY KEY (id);


--
-- Name: active_storage_blobs active_storage_blobs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_blobs
    ADD CONSTRAINT active_storage_blobs_pkey PRIMARY KEY (id);


--
-- Name: active_storage_variant_records active_storage_variant_records_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_variant_records
    ADD CONSTRAINT active_storage_variant_records_pkey PRIMARY KEY (id);


--
-- Name: ar_internal_metadata ar_internal_metadata_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ar_internal_metadata
    ADD CONSTRAINT ar_internal_metadata_pkey PRIMARY KEY (key);


--
-- Name: capital_assets capital_assets_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.capital_assets
    ADD CONSTRAINT capital_assets_pkey PRIMARY KEY (id);


--
-- Name: charge_waivers charge_waivers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.charge_waivers
    ADD CONSTRAINT charge_waivers_pkey PRIMARY KEY (id);


--
-- Name: charges charges_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.charges
    ADD CONSTRAINT charges_pkey PRIMARY KEY (id);


--
-- Name: depreciation_entries depreciation_entries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.depreciation_entries
    ADD CONSTRAINT depreciation_entries_pkey PRIMARY KEY (id);


--
-- Name: document_attachments document_attachments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.document_attachments
    ADD CONSTRAINT document_attachments_pkey PRIMARY KEY (id);


--
-- Name: entities entities_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entities
    ADD CONSTRAINT entities_pkey PRIMARY KEY (id);


--
-- Name: rent_terms excl_rent_terms_non_overlapping_dates; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rent_terms
    ADD CONSTRAINT excl_rent_terms_non_overlapping_dates EXCLUDE USING gist (tenancy_id WITH =, daterange(effective_from, effective_until, '[]'::text) WITH &&);


--
-- Name: tenancies excl_tenancies_non_overlapping_dates; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tenancies
    ADD CONSTRAINT excl_tenancies_non_overlapping_dates EXCLUDE USING gist (rentable_unit_id WITH =, daterange(commencement_date, termination_date, '[]'::text) WITH &&);


--
-- Name: expense_lines expense_lines_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expense_lines
    ADD CONSTRAINT expense_lines_pkey PRIMARY KEY (id);


--
-- Name: expenses expenses_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expenses
    ADD CONSTRAINT expenses_pkey PRIMARY KEY (id);


--
-- Name: imported_transactions imported_transactions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.imported_transactions
    ADD CONSTRAINT imported_transactions_pkey PRIMARY KEY (id);


--
-- Name: journal_entries journal_entries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_entries
    ADD CONSTRAINT journal_entries_pkey PRIMARY KEY (id);


--
-- Name: memberships memberships_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.memberships
    ADD CONSTRAINT memberships_pkey PRIMARY KEY (id);


--
-- Name: opening_balances opening_balances_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.opening_balances
    ADD CONSTRAINT opening_balances_pkey PRIMARY KEY (id);


--
-- Name: parties parties_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.parties
    ADD CONSTRAINT parties_pkey PRIMARY KEY (id);


--
-- Name: party_aliases party_aliases_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.party_aliases
    ADD CONSTRAINT party_aliases_pkey PRIMARY KEY (id);


--
-- Name: postings postings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.postings
    ADD CONSTRAINT postings_pkey PRIMARY KEY (id);


--
-- Name: properties properties_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.properties
    ADD CONSTRAINT properties_pkey PRIMARY KEY (id);


--
-- Name: property_tax_profiles property_tax_profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.property_tax_profiles
    ADD CONSTRAINT property_tax_profiles_pkey PRIMARY KEY (id);


--
-- Name: property_tax_review_resolutions property_tax_review_resolutions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.property_tax_review_resolutions
    ADD CONSTRAINT property_tax_review_resolutions_pkey PRIMARY KEY (id);


--
-- Name: receipts receipts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.receipts
    ADD CONSTRAINT receipts_pkey PRIMARY KEY (id);


--
-- Name: rent_terms rent_terms_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rent_terms
    ADD CONSTRAINT rent_terms_pkey PRIMARY KEY (id);


--
-- Name: rentable_units rentable_units_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rentable_units
    ADD CONSTRAINT rentable_units_pkey PRIMARY KEY (id);


--
-- Name: schema_migrations schema_migrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.schema_migrations
    ADD CONSTRAINT schema_migrations_pkey PRIMARY KEY (version);


--
-- Name: security_deposit_transactions security_deposit_transactions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_deposit_transactions
    ADD CONSTRAINT security_deposit_transactions_pkey PRIMARY KEY (id);


--
-- Name: security_deposits security_deposits_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_deposits
    ADD CONSTRAINT security_deposits_pkey PRIMARY KEY (id);


--
-- Name: sessions sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT sessions_pkey PRIMARY KEY (id);


--
-- Name: source_documents source_documents_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.source_documents
    ADD CONSTRAINT source_documents_pkey PRIMARY KEY (id);


--
-- Name: tenancies tenancies_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tenancies
    ADD CONSTRAINT tenancies_pkey PRIMARY KEY (id);


--
-- Name: tenancy_parties tenancy_parties_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tenancy_parties
    ADD CONSTRAINT tenancy_parties_pkey PRIMARY KEY (id);


--
-- Name: tenant_portal_accesses tenant_portal_accesses_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tenant_portal_accesses
    ADD CONSTRAINT tenant_portal_accesses_pkey PRIMARY KEY (id);


--
-- Name: transfers transfers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transfers
    ADD CONSTRAINT transfers_pkey PRIMARY KEY (id);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: vendor_rules vendor_rules_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_rules
    ADD CONSTRAINT vendor_rules_pkey PRIMARY KEY (id);


--
-- Name: idx_accounting_period_events_entity_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_accounting_period_events_entity_created_at ON public.accounting_period_events USING btree (entity_id, created_at);


--
-- Name: idx_imported_txns_confirmed_source; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_imported_txns_confirmed_source ON public.imported_transactions USING btree (confirmed_source_type, confirmed_source_id) WHERE (confirmed_source_id IS NOT NULL);


--
-- Name: idx_imported_txns_entity_src_method_ext_ref; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_imported_txns_entity_src_method_ext_ref ON public.imported_transactions USING btree (entity_id, source, payment_method, external_reference) WHERE ((payment_method IS NOT NULL) AND (external_reference IS NOT NULL) AND ((source)::text <> ALL (ARRAY[('csv_upload'::character varying)::text, ('ofx_upload'::character varying)::text])));


--
-- Name: idx_imported_txns_statement_account_ext_ref; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_imported_txns_statement_account_ext_ref ON public.imported_transactions USING btree (entity_id, source, payment_method, payment_account_id, external_reference) NULLS NOT DISTINCT WHERE ((payment_method IS NOT NULL) AND (external_reference IS NOT NULL) AND ((source)::text = ANY (ARRAY[('csv_upload'::character varying)::text, ('ofx_upload'::character varying)::text])));


--
-- Name: idx_journal_entries_single_reversal; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_journal_entries_single_reversal ON public.journal_entries USING btree (reversal_of_id) WHERE (reversal_of_id IS NOT NULL);


--
-- Name: idx_journal_entries_source_event; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_journal_entries_source_event ON public.journal_entries USING btree (entity_id, source_type, source_id, event_type);


--
-- Name: idx_parties_entity_id_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_parties_entity_id_id ON public.parties USING btree (entity_id, id);


--
-- Name: idx_source_documents_entity_id_sha256; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_source_documents_entity_id_sha256 ON public.source_documents USING btree (entity_id, attachment_sha256);


--
-- Name: idx_tax_review_resolutions_on_prop_year_entry; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_tax_review_resolutions_on_prop_year_entry ON public.property_tax_review_resolutions USING btree (property_id, tax_year, journal_entry_id);


--
-- Name: idx_tenancy_parties_exact_dup; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_tenancy_parties_exact_dup ON public.tenancy_parties USING btree (tenancy_id, party_id, role, effective_from);


--
-- Name: idx_tenant_portal_accesses_active_party; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_tenant_portal_accesses_active_party ON public.tenant_portal_accesses USING btree (party_id) WHERE (revoked_at IS NULL);


--
-- Name: idx_tenant_portal_accesses_token_digest; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_tenant_portal_accesses_token_digest ON public.tenant_portal_accesses USING btree (token_digest) WHERE (token_digest IS NOT NULL);


--
-- Name: idx_tenant_portal_accesses_user_revoked; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_tenant_portal_accesses_user_revoked ON public.tenant_portal_accesses USING btree (user_id, revoked_at);


--
-- Name: idx_transfers_entity_occurred_on; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_transfers_entity_occurred_on ON public.transfers USING btree (entity_id, occurred_on);


--
-- Name: index_accounting_period_events_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_accounting_period_events_on_entity_id ON public.accounting_period_events USING btree (entity_id);


--
-- Name: index_accounting_period_events_on_performed_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_accounting_period_events_on_performed_by_id ON public.accounting_period_events USING btree (performed_by_id);


--
-- Name: index_accounts_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_accounts_on_entity_id ON public.accounts USING btree (entity_id);


--
-- Name: index_accounts_on_entity_id_and_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_accounts_on_entity_id_and_id ON public.accounts USING btree (entity_id, id);


--
-- Name: index_accounts_on_entity_id_and_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_accounts_on_entity_id_and_key ON public.accounts USING btree (entity_id, key);


--
-- Name: index_active_storage_attachments_on_blob_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_active_storage_attachments_on_blob_id ON public.active_storage_attachments USING btree (blob_id);


--
-- Name: index_active_storage_attachments_uniqueness; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_active_storage_attachments_uniqueness ON public.active_storage_attachments USING btree (record_type, record_id, name, blob_id);


--
-- Name: index_active_storage_blobs_on_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_active_storage_blobs_on_key ON public.active_storage_blobs USING btree (key);


--
-- Name: index_active_storage_variant_records_uniqueness; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_active_storage_variant_records_uniqueness ON public.active_storage_variant_records USING btree (blob_id, variation_digest);


--
-- Name: index_capital_assets_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_capital_assets_on_entity_id ON public.capital_assets USING btree (entity_id);


--
-- Name: index_capital_assets_on_entity_id_and_placed_in_service_on; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_capital_assets_on_entity_id_and_placed_in_service_on ON public.capital_assets USING btree (entity_id, placed_in_service_on);


--
-- Name: index_capital_assets_on_payment_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_capital_assets_on_payment_account_id ON public.capital_assets USING btree (payment_account_id);


--
-- Name: index_capital_assets_on_property_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_capital_assets_on_property_id ON public.capital_assets USING btree (property_id);


--
-- Name: index_capital_assets_on_property_id_and_voided_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_capital_assets_on_property_id_and_voided_at ON public.capital_assets USING btree (property_id, voided_at);


--
-- Name: index_capital_assets_on_rentable_unit_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_capital_assets_on_rentable_unit_id ON public.capital_assets USING btree (rentable_unit_id);


--
-- Name: index_capital_assets_on_superseded_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_capital_assets_on_superseded_by_id ON public.capital_assets USING btree (superseded_by_id);


--
-- Name: index_charge_waivers_on_charge_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_charge_waivers_on_charge_id ON public.charge_waivers USING btree (charge_id);


--
-- Name: index_charge_waivers_on_voided_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_charge_waivers_on_voided_at ON public.charge_waivers USING btree (voided_at);


--
-- Name: index_charges_on_charge_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_charges_on_charge_date ON public.charges USING btree (charge_date);


--
-- Name: index_charges_on_charge_kind; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_charges_on_charge_kind ON public.charges USING btree (charge_kind);


--
-- Name: index_charges_on_due_on; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_charges_on_due_on ON public.charges USING btree (due_on);


--
-- Name: index_charges_on_rent_term_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_charges_on_rent_term_id ON public.charges USING btree (rent_term_id);


--
-- Name: index_charges_on_service_period_start; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_charges_on_service_period_start ON public.charges USING btree (service_period_start);


--
-- Name: index_charges_on_source_expense_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_charges_on_source_expense_id ON public.charges USING btree (source_expense_id);


--
-- Name: index_charges_on_superseded_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_charges_on_superseded_by_id ON public.charges USING btree (superseded_by_id);


--
-- Name: index_charges_on_tenancy_and_service_period_for_live_rent; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_charges_on_tenancy_and_service_period_for_live_rent ON public.charges USING btree (tenancy_id, service_period_start) WHERE (((charge_kind)::text = 'rent'::text) AND (voided_at IS NULL));


--
-- Name: index_charges_on_tenancy_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_charges_on_tenancy_id ON public.charges USING btree (tenancy_id);


--
-- Name: index_charges_on_voided_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_charges_on_voided_at ON public.charges USING btree (voided_at);


--
-- Name: index_depreciation_entries_on_capital_asset_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_depreciation_entries_on_capital_asset_id ON public.depreciation_entries USING btree (capital_asset_id);


--
-- Name: index_depreciation_entries_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_depreciation_entries_on_entity_id ON public.depreciation_entries USING btree (entity_id);


--
-- Name: index_depreciation_entries_on_superseded_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_depreciation_entries_on_superseded_by_id ON public.depreciation_entries USING btree (superseded_by_id);


--
-- Name: index_depreciation_entries_unique_active_per_year; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_depreciation_entries_unique_active_per_year ON public.depreciation_entries USING btree (capital_asset_id, tax_year) WHERE (voided_at IS NULL);


--
-- Name: index_document_attachments_on_attachable; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_document_attachments_on_attachable ON public.document_attachments USING btree (attachable_type, attachable_id);


--
-- Name: index_document_attachments_on_entity_and_attachable; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_document_attachments_on_entity_and_attachable ON public.document_attachments USING btree (entity_id, attachable_type, attachable_id);


--
-- Name: index_document_attachments_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_document_attachments_on_entity_id ON public.document_attachments USING btree (entity_id);


--
-- Name: index_expense_lines_on_expense_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_expense_lines_on_expense_id ON public.expense_lines USING btree (expense_id);


--
-- Name: index_expense_lines_on_expense_id_and_position; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_expense_lines_on_expense_id_and_position ON public.expense_lines USING btree (expense_id, "position");


--
-- Name: index_expense_lines_on_property_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_expense_lines_on_property_id ON public.expense_lines USING btree (property_id);


--
-- Name: index_expense_lines_on_rentable_unit_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_expense_lines_on_rentable_unit_id ON public.expense_lines USING btree (rentable_unit_id);


--
-- Name: index_expenses_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_expenses_on_entity_id ON public.expenses USING btree (entity_id);


--
-- Name: index_expenses_on_expense_kind; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_expenses_on_expense_kind ON public.expenses USING btree (expense_kind);


--
-- Name: index_expenses_on_paid_on; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_expenses_on_paid_on ON public.expenses USING btree (paid_on);


--
-- Name: index_expenses_on_payment_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_expenses_on_payment_account_id ON public.expenses USING btree (payment_account_id);


--
-- Name: index_expenses_on_property_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_expenses_on_property_id ON public.expenses USING btree (property_id);


--
-- Name: index_expenses_on_property_id_and_paid_on; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_expenses_on_property_id_and_paid_on ON public.expenses USING btree (property_id, paid_on);


--
-- Name: index_expenses_on_rentable_unit_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_expenses_on_rentable_unit_id ON public.expenses USING btree (rentable_unit_id);


--
-- Name: index_expenses_on_superseded_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_expenses_on_superseded_by_id ON public.expenses USING btree (superseded_by_id);


--
-- Name: index_expenses_on_superseded_by_id_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_expenses_on_superseded_by_id_unique ON public.expenses USING btree (superseded_by_id) WHERE (superseded_by_id IS NOT NULL);


--
-- Name: index_expenses_on_voided_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_expenses_on_voided_at ON public.expenses USING btree (voided_at);


--
-- Name: index_imported_transactions_on_counterparty_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_imported_transactions_on_counterparty_account_id ON public.imported_transactions USING btree (counterparty_account_id);


--
-- Name: index_imported_transactions_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_imported_transactions_on_entity_id ON public.imported_transactions USING btree (entity_id);


--
-- Name: index_imported_transactions_on_matched_party_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_imported_transactions_on_matched_party_id ON public.imported_transactions USING btree (matched_party_id);


--
-- Name: index_imported_transactions_on_matched_property_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_imported_transactions_on_matched_property_id ON public.imported_transactions USING btree (matched_property_id);


--
-- Name: index_imported_transactions_on_matched_rentable_unit_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_imported_transactions_on_matched_rentable_unit_id ON public.imported_transactions USING btree (matched_rentable_unit_id);


--
-- Name: index_imported_transactions_on_matched_tenancy_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_imported_transactions_on_matched_tenancy_id ON public.imported_transactions USING btree (matched_tenancy_id);


--
-- Name: index_imported_transactions_on_payment_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_imported_transactions_on_payment_account_id ON public.imported_transactions USING btree (payment_account_id);


--
-- Name: index_imported_transactions_on_source_document_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_imported_transactions_on_source_document_id ON public.imported_transactions USING btree (source_document_id);


--
-- Name: index_journal_entries_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_journal_entries_on_entity_id ON public.journal_entries USING btree (entity_id);


--
-- Name: index_journal_entries_on_entity_id_and_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_journal_entries_on_entity_id_and_id ON public.journal_entries USING btree (entity_id, id);


--
-- Name: index_journal_entries_on_entity_id_and_occurred_on_and_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_journal_entries_on_entity_id_and_occurred_on_and_id ON public.journal_entries USING btree (entity_id, occurred_on, id);


--
-- Name: index_journal_entries_on_occurred_on; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_journal_entries_on_occurred_on ON public.journal_entries USING btree (occurred_on);


--
-- Name: index_memberships_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_memberships_on_entity_id ON public.memberships USING btree (entity_id);


--
-- Name: index_memberships_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_memberships_on_user_id ON public.memberships USING btree (user_id);


--
-- Name: index_memberships_on_user_id_and_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_memberships_on_user_id_and_entity_id ON public.memberships USING btree (user_id, entity_id);


--
-- Name: index_opening_balances_on_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_opening_balances_on_account_id ON public.opening_balances USING btree (account_id);


--
-- Name: index_opening_balances_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_opening_balances_on_entity_id ON public.opening_balances USING btree (entity_id);


--
-- Name: index_opening_balances_on_party_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_opening_balances_on_party_id ON public.opening_balances USING btree (party_id);


--
-- Name: index_opening_balances_on_property_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_opening_balances_on_property_id ON public.opening_balances USING btree (property_id);


--
-- Name: index_opening_balances_on_rentable_unit_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_opening_balances_on_rentable_unit_id ON public.opening_balances USING btree (rentable_unit_id);


--
-- Name: index_opening_balances_on_tenancy_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_opening_balances_on_tenancy_id ON public.opening_balances USING btree (tenancy_id);


--
-- Name: index_parties_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_parties_on_entity_id ON public.parties USING btree (entity_id);


--
-- Name: index_party_aliases_on_party_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_party_aliases_on_party_id ON public.party_aliases USING btree (party_id);


--
-- Name: index_party_aliases_on_party_id_and_lower_alias_name; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_party_aliases_on_party_id_and_lower_alias_name ON public.party_aliases USING btree (party_id, lower((alias_name)::text));


--
-- Name: index_postings_on_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_postings_on_account_id ON public.postings USING btree (account_id);


--
-- Name: index_postings_on_account_id_and_journal_entry_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_postings_on_account_id_and_journal_entry_id ON public.postings USING btree (account_id, journal_entry_id);


--
-- Name: index_postings_on_account_id_and_property_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_postings_on_account_id_and_property_id ON public.postings USING btree (account_id, property_id);


--
-- Name: index_postings_on_account_id_and_tenancy_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_postings_on_account_id_and_tenancy_id ON public.postings USING btree (account_id, tenancy_id);


--
-- Name: index_postings_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_postings_on_entity_id ON public.postings USING btree (entity_id);


--
-- Name: index_postings_on_journal_entry_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_postings_on_journal_entry_id ON public.postings USING btree (journal_entry_id);


--
-- Name: index_postings_on_party_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_postings_on_party_id ON public.postings USING btree (party_id);


--
-- Name: index_postings_on_property_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_postings_on_property_id ON public.postings USING btree (property_id);


--
-- Name: index_postings_on_property_id_and_journal_entry_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_postings_on_property_id_and_journal_entry_id ON public.postings USING btree (property_id, journal_entry_id);


--
-- Name: index_postings_on_rentable_unit_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_postings_on_rentable_unit_id ON public.postings USING btree (rentable_unit_id);


--
-- Name: index_postings_on_tenancy_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_postings_on_tenancy_id ON public.postings USING btree (tenancy_id);


--
-- Name: index_postings_on_tenancy_id_and_journal_entry_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_postings_on_tenancy_id_and_journal_entry_id ON public.postings USING btree (tenancy_id, journal_entry_id);


--
-- Name: index_properties_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_properties_on_entity_id ON public.properties USING btree (entity_id);


--
-- Name: index_property_tax_profiles_on_property_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_property_tax_profiles_on_property_id ON public.property_tax_profiles USING btree (property_id);


--
-- Name: index_property_tax_profiles_on_property_id_and_tax_year; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_property_tax_profiles_on_property_id_and_tax_year ON public.property_tax_profiles USING btree (property_id, tax_year);


--
-- Name: index_property_tax_review_resolutions_on_journal_entry_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_property_tax_review_resolutions_on_journal_entry_id ON public.property_tax_review_resolutions USING btree (journal_entry_id);


--
-- Name: index_property_tax_review_resolutions_on_property_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_property_tax_review_resolutions_on_property_id ON public.property_tax_review_resolutions USING btree (property_id);


--
-- Name: index_receipts_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_receipts_on_entity_id ON public.receipts USING btree (entity_id);


--
-- Name: index_receipts_on_entity_method_account_external_ref_active; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_receipts_on_entity_method_account_external_ref_active ON public.receipts USING btree (entity_id, payment_method, payment_account_id, external_reference) NULLS NOT DISTINCT WHERE ((external_reference IS NOT NULL) AND (voided_at IS NULL));


--
-- Name: index_receipts_on_payer_party_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_receipts_on_payer_party_id ON public.receipts USING btree (payer_party_id);


--
-- Name: index_receipts_on_payment_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_receipts_on_payment_account_id ON public.receipts USING btree (payment_account_id);


--
-- Name: index_receipts_on_received_on; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_receipts_on_received_on ON public.receipts USING btree (received_on);


--
-- Name: index_receipts_on_superseded_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_receipts_on_superseded_by_id ON public.receipts USING btree (superseded_by_id);


--
-- Name: index_receipts_on_superseded_by_id_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_receipts_on_superseded_by_id_unique ON public.receipts USING btree (superseded_by_id) WHERE (superseded_by_id IS NOT NULL);


--
-- Name: index_receipts_on_tenancy_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_receipts_on_tenancy_id ON public.receipts USING btree (tenancy_id);


--
-- Name: index_receipts_on_voided_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_receipts_on_voided_at ON public.receipts USING btree (voided_at);


--
-- Name: index_rent_terms_on_tenancy_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rent_terms_on_tenancy_id ON public.rent_terms USING btree (tenancy_id);


--
-- Name: index_rent_terms_on_tenancy_id_and_effective_from; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_rent_terms_on_tenancy_id_and_effective_from ON public.rent_terms USING btree (tenancy_id, effective_from);


--
-- Name: index_rentable_units_on_property_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rentable_units_on_property_id ON public.rentable_units USING btree (property_id);


--
-- Name: index_rentable_units_on_property_id_and_lower_identifier; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_rentable_units_on_property_id_and_lower_identifier ON public.rentable_units USING btree (property_id, lower((unit_identifier)::text)) WHERE (unit_identifier IS NOT NULL);


--
-- Name: index_sdt_on_deposit_and_kind; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_sdt_on_deposit_and_kind ON public.security_deposit_transactions USING btree (security_deposit_id, transaction_kind);


--
-- Name: index_sdt_on_unique_superseded_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_sdt_on_unique_superseded_by_id ON public.security_deposit_transactions USING btree (superseded_by_id) WHERE (superseded_by_id IS NOT NULL);


--
-- Name: index_security_deposit_transactions_on_charge_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_security_deposit_transactions_on_charge_id ON public.security_deposit_transactions USING btree (charge_id);


--
-- Name: index_security_deposit_transactions_on_occurred_on; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_security_deposit_transactions_on_occurred_on ON public.security_deposit_transactions USING btree (occurred_on);


--
-- Name: index_security_deposit_transactions_on_party_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_security_deposit_transactions_on_party_id ON public.security_deposit_transactions USING btree (party_id);


--
-- Name: index_security_deposit_transactions_on_payment_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_security_deposit_transactions_on_payment_account_id ON public.security_deposit_transactions USING btree (payment_account_id);


--
-- Name: index_security_deposit_transactions_on_security_deposit_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_security_deposit_transactions_on_security_deposit_id ON public.security_deposit_transactions USING btree (security_deposit_id);


--
-- Name: index_security_deposit_transactions_on_superseded_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_security_deposit_transactions_on_superseded_by_id ON public.security_deposit_transactions USING btree (superseded_by_id);


--
-- Name: index_security_deposit_transactions_on_voided_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_security_deposit_transactions_on_voided_at ON public.security_deposit_transactions USING btree (voided_at);


--
-- Name: index_security_deposits_on_tenancy_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_security_deposits_on_tenancy_id ON public.security_deposits USING btree (tenancy_id);


--
-- Name: index_sessions_on_current_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_sessions_on_current_entity_id ON public.sessions USING btree (current_entity_id);


--
-- Name: index_sessions_on_expires_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_sessions_on_expires_at ON public.sessions USING btree (expires_at);


--
-- Name: index_sessions_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_sessions_on_user_id ON public.sessions USING btree (user_id);


--
-- Name: index_source_documents_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_source_documents_on_entity_id ON public.source_documents USING btree (entity_id);


--
-- Name: index_source_documents_on_payment_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_source_documents_on_payment_account_id ON public.source_documents USING btree (payment_account_id);


--
-- Name: index_tenancies_on_rentable_unit_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_tenancies_on_rentable_unit_id ON public.tenancies USING btree (rentable_unit_id);


--
-- Name: index_tenancy_parties_on_party_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_tenancy_parties_on_party_id ON public.tenancy_parties USING btree (party_id);


--
-- Name: index_tenancy_parties_on_tenancy_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_tenancy_parties_on_tenancy_id ON public.tenancy_parties USING btree (tenancy_id);


--
-- Name: index_tenant_portal_accesses_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_tenant_portal_accesses_on_entity_id ON public.tenant_portal_accesses USING btree (entity_id);


--
-- Name: index_tenant_portal_accesses_on_invited_by_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_tenant_portal_accesses_on_invited_by_user_id ON public.tenant_portal_accesses USING btree (invited_by_user_id);


--
-- Name: index_tenant_portal_accesses_on_party_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_tenant_portal_accesses_on_party_id ON public.tenant_portal_accesses USING btree (party_id);


--
-- Name: index_tenant_portal_accesses_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_tenant_portal_accesses_on_user_id ON public.tenant_portal_accesses USING btree (user_id);


--
-- Name: index_transfers_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_transfers_on_entity_id ON public.transfers USING btree (entity_id);


--
-- Name: index_transfers_on_from_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_transfers_on_from_account_id ON public.transfers USING btree (from_account_id);


--
-- Name: index_transfers_on_superseded_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_transfers_on_superseded_by_id ON public.transfers USING btree (superseded_by_id);


--
-- Name: index_transfers_on_to_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_transfers_on_to_account_id ON public.transfers USING btree (to_account_id);


--
-- Name: index_users_on_email; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_users_on_email ON public.users USING btree (email);


--
-- Name: index_vendor_rules_on_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_rules_on_entity_id ON public.vendor_rules USING btree (entity_id);


--
-- Name: index_vendor_rules_on_entity_id_and_match_pattern; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_vendor_rules_on_entity_id_and_match_pattern ON public.vendor_rules USING btree (entity_id, match_pattern);


--
-- Name: index_vendor_rules_on_property_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_rules_on_property_id ON public.vendor_rules USING btree (property_id);


--
-- Name: index_vendor_rules_on_rentable_unit_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_rules_on_rentable_unit_id ON public.vendor_rules USING btree (rentable_unit_id);


--
-- Name: journal_entries trg_journal_entries_balanced; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER trg_journal_entries_balanced AFTER INSERT ON public.journal_entries DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_journal_entry_balanced();


--
-- Name: journal_entries trg_journal_entries_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_journal_entries_immutable BEFORE DELETE OR UPDATE ON public.journal_entries FOR EACH ROW EXECUTE FUNCTION public.prevent_ledger_mutation();


--
-- Name: postings trg_postings_balanced; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER trg_postings_balanced AFTER INSERT ON public.postings DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_journal_entry_balanced();


--
-- Name: postings trg_postings_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_postings_immutable BEFORE DELETE OR UPDATE ON public.postings FOR EACH ROW EXECUTE FUNCTION public.prevent_ledger_mutation();


--
-- Name: postings fk_postings_entity_account; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.postings
    ADD CONSTRAINT fk_postings_entity_account FOREIGN KEY (entity_id, account_id) REFERENCES public.accounts(entity_id, id);


--
-- Name: postings fk_postings_entity_journal_entry; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.postings
    ADD CONSTRAINT fk_postings_entity_journal_entry FOREIGN KEY (entity_id, journal_entry_id) REFERENCES public.journal_entries(entity_id, id);


--
-- Name: security_deposit_transactions fk_rails_02a8b06db9; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_deposit_transactions
    ADD CONSTRAINT fk_rails_02a8b06db9 FOREIGN KEY (security_deposit_id) REFERENCES public.security_deposits(id);


--
-- Name: opening_balances fk_rails_047a364d80; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.opening_balances
    ADD CONSTRAINT fk_rails_047a364d80 FOREIGN KEY (rentable_unit_id) REFERENCES public.rentable_units(id);


--
-- Name: expenses fk_rails_077e673f20; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expenses
    ADD CONSTRAINT fk_rails_077e673f20 FOREIGN KEY (payment_account_id) REFERENCES public.accounts(id) ON DELETE RESTRICT;


--
-- Name: postings fk_rails_0827d19e43; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.postings
    ADD CONSTRAINT fk_rails_0827d19e43 FOREIGN KEY (entity_id) REFERENCES public.entities(id);


--
-- Name: transfers fk_rails_0ed16a9709; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transfers
    ADD CONSTRAINT fk_rails_0ed16a9709 FOREIGN KEY (to_account_id) REFERENCES public.accounts(id) ON DELETE RESTRICT;


--
-- Name: imported_transactions fk_rails_129b19d398; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.imported_transactions
    ADD CONSTRAINT fk_rails_129b19d398 FOREIGN KEY (payment_account_id) REFERENCES public.accounts(id);


--
-- Name: expenses fk_rails_17d425cd05; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expenses
    ADD CONSTRAINT fk_rails_17d425cd05 FOREIGN KEY (rentable_unit_id) REFERENCES public.rentable_units(id);


--
-- Name: receipts fk_rails_18d4430709; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.receipts
    ADD CONSTRAINT fk_rails_18d4430709 FOREIGN KEY (superseded_by_id) REFERENCES public.receipts(id);


--
-- Name: depreciation_entries fk_rails_19968c58ee; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.depreciation_entries
    ADD CONSTRAINT fk_rails_19968c58ee FOREIGN KEY (capital_asset_id) REFERENCES public.capital_assets(id) ON DELETE RESTRICT;


--
-- Name: security_deposit_transactions fk_rails_1c9feecc46; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_deposit_transactions
    ADD CONSTRAINT fk_rails_1c9feecc46 FOREIGN KEY (payment_account_id) REFERENCES public.accounts(id) ON DELETE RESTRICT;


--
-- Name: property_tax_review_resolutions fk_rails_1e891a7925; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.property_tax_review_resolutions
    ADD CONSTRAINT fk_rails_1e891a7925 FOREIGN KEY (property_id) REFERENCES public.properties(id);


--
-- Name: properties fk_rails_2099f97647; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.properties
    ADD CONSTRAINT fk_rails_2099f97647 FOREIGN KEY (entity_id) REFERENCES public.entities(id);


--
-- Name: rent_terms fk_rails_2456d86d4b; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rent_terms
    ADD CONSTRAINT fk_rails_2456d86d4b FOREIGN KEY (tenancy_id) REFERENCES public.tenancies(id);


--
-- Name: accounting_period_events fk_rails_2f1c8fc276; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounting_period_events
    ADD CONSTRAINT fk_rails_2f1c8fc276 FOREIGN KEY (entity_id) REFERENCES public.entities(id);


--
-- Name: postings fk_rails_317b87bc60; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.postings
    ADD CONSTRAINT fk_rails_317b87bc60 FOREIGN KEY (account_id) REFERENCES public.accounts(id);


--
-- Name: accounts fk_rails_34ab65bee2; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT fk_rails_34ab65bee2 FOREIGN KEY (entity_id) REFERENCES public.entities(id);


--
-- Name: imported_transactions fk_rails_34f86e6448; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.imported_transactions
    ADD CONSTRAINT fk_rails_34f86e6448 FOREIGN KEY (matched_property_id) REFERENCES public.properties(id) ON DELETE SET NULL;


--
-- Name: tenant_portal_accesses fk_rails_381a04a820; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tenant_portal_accesses
    ADD CONSTRAINT fk_rails_381a04a820 FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: capital_assets fk_rails_381f5f0126; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.capital_assets
    ADD CONSTRAINT fk_rails_381f5f0126 FOREIGN KEY (payment_account_id) REFERENCES public.accounts(id) ON DELETE RESTRICT;


--
-- Name: capital_assets fk_rails_39de9f0e76; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.capital_assets
    ADD CONSTRAINT fk_rails_39de9f0e76 FOREIGN KEY (property_id) REFERENCES public.properties(id) ON DELETE RESTRICT;


--
-- Name: transfers fk_rails_3b260aee3c; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transfers
    ADD CONSTRAINT fk_rails_3b260aee3c FOREIGN KEY (from_account_id) REFERENCES public.accounts(id) ON DELETE RESTRICT;


--
-- Name: rentable_units fk_rails_3b28edff8f; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rentable_units
    ADD CONSTRAINT fk_rails_3b28edff8f FOREIGN KEY (property_id) REFERENCES public.properties(id);


--
-- Name: vendor_rules fk_rails_40432519dc; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_rules
    ADD CONSTRAINT fk_rails_40432519dc FOREIGN KEY (rentable_unit_id) REFERENCES public.rentable_units(id) ON DELETE SET NULL;


--
-- Name: charges fk_rails_4546257a4a; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.charges
    ADD CONSTRAINT fk_rails_4546257a4a FOREIGN KEY (tenancy_id) REFERENCES public.tenancies(id);


--
-- Name: vendor_rules fk_rails_45ca64f923; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_rules
    ADD CONSTRAINT fk_rails_45ca64f923 FOREIGN KEY (entity_id) REFERENCES public.entities(id);


--
-- Name: receipts fk_rails_48e1403c3d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.receipts
    ADD CONSTRAINT fk_rails_48e1403c3d FOREIGN KEY (payer_party_id) REFERENCES public.parties(id);


--
-- Name: postings fk_rails_53cde16805; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.postings
    ADD CONSTRAINT fk_rails_53cde16805 FOREIGN KEY (property_id) REFERENCES public.properties(id);


--
-- Name: receipts fk_rails_5832cbde92; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.receipts
    ADD CONSTRAINT fk_rails_5832cbde92 FOREIGN KEY (payment_account_id) REFERENCES public.accounts(id) ON DELETE RESTRICT;


--
-- Name: expenses fk_rails_59a5f74e3b; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expenses
    ADD CONSTRAINT fk_rails_59a5f74e3b FOREIGN KEY (superseded_by_id) REFERENCES public.expenses(id);


--
-- Name: tenancies fk_rails_62ef675938; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tenancies
    ADD CONSTRAINT fk_rails_62ef675938 FOREIGN KEY (rentable_unit_id) REFERENCES public.rentable_units(id);


--
-- Name: journal_entries fk_rails_6cf871fa37; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_entries
    ADD CONSTRAINT fk_rails_6cf871fa37 FOREIGN KEY (reversal_of_id) REFERENCES public.journal_entries(id);


--
-- Name: opening_balances fk_rails_71986b909a; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.opening_balances
    ADD CONSTRAINT fk_rails_71986b909a FOREIGN KEY (account_id) REFERENCES public.accounts(id);


--
-- Name: document_attachments fk_rails_7332121c54; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.document_attachments
    ADD CONSTRAINT fk_rails_7332121c54 FOREIGN KEY (entity_id) REFERENCES public.entities(id);


--
-- Name: expense_lines fk_rails_744c0bedb5; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expense_lines
    ADD CONSTRAINT fk_rails_744c0bedb5 FOREIGN KEY (expense_id) REFERENCES public.expenses(id) ON DELETE CASCADE;


--
-- Name: sessions fk_rails_758836b4f0; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT fk_rails_758836b4f0 FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: tenant_portal_accesses fk_rails_7b519e3e2a; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tenant_portal_accesses
    ADD CONSTRAINT fk_rails_7b519e3e2a FOREIGN KEY (entity_id) REFERENCES public.entities(id);


--
-- Name: party_aliases fk_rails_7e6aa905a8; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.party_aliases
    ADD CONSTRAINT fk_rails_7e6aa905a8 FOREIGN KEY (party_id) REFERENCES public.parties(id);


--
-- Name: receipts fk_rails_85f667f698; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.receipts
    ADD CONSTRAINT fk_rails_85f667f698 FOREIGN KEY (tenancy_id) REFERENCES public.tenancies(id);


--
-- Name: postings fk_rails_872faa433a; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.postings
    ADD CONSTRAINT fk_rails_872faa433a FOREIGN KEY (rentable_unit_id) REFERENCES public.rentable_units(id);


--
-- Name: imported_transactions fk_rails_878dbb8893; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.imported_transactions
    ADD CONSTRAINT fk_rails_878dbb8893 FOREIGN KEY (counterparty_account_id) REFERENCES public.accounts(id);


--
-- Name: capital_assets fk_rails_8952c13c9e; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.capital_assets
    ADD CONSTRAINT fk_rails_8952c13c9e FOREIGN KEY (superseded_by_id) REFERENCES public.capital_assets(id);


--
-- Name: depreciation_entries fk_rails_8d75ba4c24; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.depreciation_entries
    ADD CONSTRAINT fk_rails_8d75ba4c24 FOREIGN KEY (superseded_by_id) REFERENCES public.depreciation_entries(id);


--
-- Name: charge_waivers fk_rails_9232694c86; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.charge_waivers
    ADD CONSTRAINT fk_rails_9232694c86 FOREIGN KEY (charge_id) REFERENCES public.charges(id);


--
-- Name: journal_entries fk_rails_92f7900dbb; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.journal_entries
    ADD CONSTRAINT fk_rails_92f7900dbb FOREIGN KEY (entity_id) REFERENCES public.entities(id);


--
-- Name: source_documents fk_rails_97d90ae4b2; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.source_documents
    ADD CONSTRAINT fk_rails_97d90ae4b2 FOREIGN KEY (entity_id) REFERENCES public.entities(id);


--
-- Name: capital_assets fk_rails_988c0ce449; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.capital_assets
    ADD CONSTRAINT fk_rails_988c0ce449 FOREIGN KEY (entity_id) REFERENCES public.entities(id) ON DELETE RESTRICT;


--
-- Name: memberships fk_rails_99326fb65d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.memberships
    ADD CONSTRAINT fk_rails_99326fb65d FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: active_storage_variant_records fk_rails_993965df05; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_variant_records
    ADD CONSTRAINT fk_rails_993965df05 FOREIGN KEY (blob_id) REFERENCES public.active_storage_blobs(id);


--
-- Name: imported_transactions fk_rails_9b87ef2152; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.imported_transactions
    ADD CONSTRAINT fk_rails_9b87ef2152 FOREIGN KEY (matched_rentable_unit_id) REFERENCES public.rentable_units(id) ON DELETE SET NULL;


--
-- Name: depreciation_entries fk_rails_9db613890b; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.depreciation_entries
    ADD CONSTRAINT fk_rails_9db613890b FOREIGN KEY (entity_id) REFERENCES public.entities(id) ON DELETE RESTRICT;


--
-- Name: postings fk_rails_9e48d90554; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.postings
    ADD CONSTRAINT fk_rails_9e48d90554 FOREIGN KEY (journal_entry_id) REFERENCES public.journal_entries(id);


--
-- Name: memberships fk_rails_9e5ce428b3; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.memberships
    ADD CONSTRAINT fk_rails_9e5ce428b3 FOREIGN KEY (entity_id) REFERENCES public.entities(id);


--
-- Name: capital_assets fk_rails_a02b077797; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.capital_assets
    ADD CONSTRAINT fk_rails_a02b077797 FOREIGN KEY (rentable_unit_id) REFERENCES public.rentable_units(id) ON DELETE RESTRICT;


--
-- Name: tenancy_parties fk_rails_a18be535cc; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tenancy_parties
    ADD CONSTRAINT fk_rails_a18be535cc FOREIGN KEY (party_id) REFERENCES public.parties(id);


--
-- Name: expenses fk_rails_a6299160c2; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expenses
    ADD CONSTRAINT fk_rails_a6299160c2 FOREIGN KEY (property_id) REFERENCES public.properties(id);


--
-- Name: source_documents fk_rails_a9f4c61ccc; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.source_documents
    ADD CONSTRAINT fk_rails_a9f4c61ccc FOREIGN KEY (payment_account_id) REFERENCES public.accounts(id);


--
-- Name: opening_balances fk_rails_ac5675e468; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.opening_balances
    ADD CONSTRAINT fk_rails_ac5675e468 FOREIGN KEY (party_id) REFERENCES public.parties(id);


--
-- Name: property_tax_profiles fk_rails_ac6ea58e0b; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.property_tax_profiles
    ADD CONSTRAINT fk_rails_ac6ea58e0b FOREIGN KEY (property_id) REFERENCES public.properties(id);


--
-- Name: transfers fk_rails_ae7f7516c8; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transfers
    ADD CONSTRAINT fk_rails_ae7f7516c8 FOREIGN KEY (entity_id) REFERENCES public.entities(id);


--
-- Name: postings fk_rails_b4e1c78855; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.postings
    ADD CONSTRAINT fk_rails_b4e1c78855 FOREIGN KEY (party_id) REFERENCES public.parties(id);


--
-- Name: opening_balances fk_rails_b75dab8791; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.opening_balances
    ADD CONSTRAINT fk_rails_b75dab8791 FOREIGN KEY (entity_id) REFERENCES public.entities(id);


--
-- Name: opening_balances fk_rails_b818dfed41; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.opening_balances
    ADD CONSTRAINT fk_rails_b818dfed41 FOREIGN KEY (property_id) REFERENCES public.properties(id);


--
-- Name: security_deposit_transactions fk_rails_b8981e986d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_deposit_transactions
    ADD CONSTRAINT fk_rails_b8981e986d FOREIGN KEY (charge_id) REFERENCES public.charges(id);


--
-- Name: imported_transactions fk_rails_ba55d48dfb; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.imported_transactions
    ADD CONSTRAINT fk_rails_ba55d48dfb FOREIGN KEY (matched_party_id) REFERENCES public.parties(id);


--
-- Name: expense_lines fk_rails_c18d7c463d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expense_lines
    ADD CONSTRAINT fk_rails_c18d7c463d FOREIGN KEY (rentable_unit_id) REFERENCES public.rentable_units(id) ON DELETE RESTRICT;


--
-- Name: active_storage_attachments fk_rails_c3b3935057; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_attachments
    ADD CONSTRAINT fk_rails_c3b3935057 FOREIGN KEY (blob_id) REFERENCES public.active_storage_blobs(id);


--
-- Name: postings fk_rails_c878410345; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.postings
    ADD CONSTRAINT fk_rails_c878410345 FOREIGN KEY (tenancy_id) REFERENCES public.tenancies(id);


--
-- Name: tenant_portal_accesses fk_rails_c8cac85f8b; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tenant_portal_accesses
    ADD CONSTRAINT fk_rails_c8cac85f8b FOREIGN KEY (invited_by_user_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: parties fk_rails_c90825d629; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.parties
    ADD CONSTRAINT fk_rails_c90825d629 FOREIGN KEY (entity_id) REFERENCES public.entities(id);


--
-- Name: security_deposits fk_rails_c9968ebd49; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_deposits
    ADD CONSTRAINT fk_rails_c9968ebd49 FOREIGN KEY (tenancy_id) REFERENCES public.tenancies(id);


--
-- Name: opening_balances fk_rails_cc347b84b9; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.opening_balances
    ADD CONSTRAINT fk_rails_cc347b84b9 FOREIGN KEY (tenancy_id) REFERENCES public.tenancies(id);


--
-- Name: transfers fk_rails_cf5bf4ea1b; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transfers
    ADD CONSTRAINT fk_rails_cf5bf4ea1b FOREIGN KEY (superseded_by_id) REFERENCES public.transfers(id) ON DELETE SET NULL;


--
-- Name: charges fk_rails_d33834b66e; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.charges
    ADD CONSTRAINT fk_rails_d33834b66e FOREIGN KEY (superseded_by_id) REFERENCES public.charges(id);


--
-- Name: security_deposit_transactions fk_rails_d3b9efd0f2; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_deposit_transactions
    ADD CONSTRAINT fk_rails_d3b9efd0f2 FOREIGN KEY (party_id) REFERENCES public.parties(id);


--
-- Name: expenses fk_rails_d481d0dab6; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expenses
    ADD CONSTRAINT fk_rails_d481d0dab6 FOREIGN KEY (entity_id) REFERENCES public.entities(id) ON DELETE RESTRICT;


--
-- Name: charges fk_rails_d6224c3740; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.charges
    ADD CONSTRAINT fk_rails_d6224c3740 FOREIGN KEY (rent_term_id) REFERENCES public.rent_terms(id);


--
-- Name: sessions fk_rails_da290e1bb8; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT fk_rails_da290e1bb8 FOREIGN KEY (current_entity_id) REFERENCES public.entities(id) ON DELETE SET NULL;


--
-- Name: property_tax_review_resolutions fk_rails_dacde355c7; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.property_tax_review_resolutions
    ADD CONSTRAINT fk_rails_dacde355c7 FOREIGN KEY (journal_entry_id) REFERENCES public.journal_entries(id);


--
-- Name: imported_transactions fk_rails_dbb269d1a9; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.imported_transactions
    ADD CONSTRAINT fk_rails_dbb269d1a9 FOREIGN KEY (entity_id) REFERENCES public.entities(id);


--
-- Name: imported_transactions fk_rails_dbfca6b8bc; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.imported_transactions
    ADD CONSTRAINT fk_rails_dbfca6b8bc FOREIGN KEY (source_document_id) REFERENCES public.source_documents(id);


--
-- Name: receipts fk_rails_dca983069d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.receipts
    ADD CONSTRAINT fk_rails_dca983069d FOREIGN KEY (entity_id) REFERENCES public.entities(id);


--
-- Name: tenant_portal_accesses fk_rails_e1fde80b65; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tenant_portal_accesses
    ADD CONSTRAINT fk_rails_e1fde80b65 FOREIGN KEY (party_id) REFERENCES public.parties(id);


--
-- Name: expense_lines fk_rails_e27bec3cab; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expense_lines
    ADD CONSTRAINT fk_rails_e27bec3cab FOREIGN KEY (property_id) REFERENCES public.properties(id) ON DELETE RESTRICT;


--
-- Name: imported_transactions fk_rails_e823483c6c; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.imported_transactions
    ADD CONSTRAINT fk_rails_e823483c6c FOREIGN KEY (matched_tenancy_id) REFERENCES public.tenancies(id);


--
-- Name: tenancy_parties fk_rails_f1b251de10; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tenancy_parties
    ADD CONSTRAINT fk_rails_f1b251de10 FOREIGN KEY (tenancy_id) REFERENCES public.tenancies(id);


--
-- Name: charges fk_rails_f42254cf87; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.charges
    ADD CONSTRAINT fk_rails_f42254cf87 FOREIGN KEY (source_expense_id) REFERENCES public.expenses(id);


--
-- Name: accounting_period_events fk_rails_f507688317; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounting_period_events
    ADD CONSTRAINT fk_rails_f507688317 FOREIGN KEY (performed_by_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: vendor_rules fk_rails_fa5dd2683e; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_rules
    ADD CONSTRAINT fk_rails_fa5dd2683e FOREIGN KEY (property_id) REFERENCES public.properties(id) ON DELETE SET NULL;


--
-- Name: security_deposit_transactions fk_rails_fb93d7ec49; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_deposit_transactions
    ADD CONSTRAINT fk_rails_fb93d7ec49 FOREIGN KEY (superseded_by_id) REFERENCES public.security_deposit_transactions(id);


--
-- Name: tenant_portal_accesses fk_tenant_portal_accesses_entity_party; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tenant_portal_accesses
    ADD CONSTRAINT fk_tenant_portal_accesses_entity_party FOREIGN KEY (entity_id, party_id) REFERENCES public.parties(entity_id, id);


--
-- PostgreSQL database dump complete
--

SET search_path TO "$user", public;

INSERT INTO "schema_migrations" (version) VALUES
('20261221000002'),
('20261221000001'),
('20261219000011'),
('20261219000010'),
('20261219000009'),
('20261219000008'),
('20261219000007'),
('20261219000006'),
('20261219000005'),
('20261219000004'),
('20261219000003'),
('20261219000002'),
('20261219000001'),
('20261218000003'),
('20261218000002'),
('20261217000001'),
('20260830000001'),
('20260829000001'),
('20260823000001'),
('20260822000004'),
('20260822000003'),
('20260822000002'),
('20260822000001'),
('20260821000001'),
('20260820000001'),
('20260817000002'),
('20260817000001'),
('20260816000010'),
('20260816000009'),
('20260816000008'),
('20260816000007'),
('20260816000006'),
('20260816000005'),
('20260816000004'),
('20260816000003'),
('20260816000002'),
('20260816000001'),
('20260815000001'),
('20260525000001'),
('20260521070000'),
('20260521060425'),
('20260521050501'),
('20260521042340'),
('20260521042338'),
('20260520050506'),
('20260520050505'),
('20260520050504'),
('20260520050503'),
('20260519020657'),
('20260519004208'),
('20260519004206'),
('20260519004148'),
('20260519004146'),
('20260506225051'),
('20260430230203'),
('20260430225658'),
('20260430224042'),
('20260430132828'),
('20260429020916'),
('20260429010627'),
('20260429000547'),
('20260428071156'),
('20260428071155'),
('20260428070947'),
('20260428070825'),
('20260428070824'),
('20260428070823'),
('20260428070623'),
('20260428070622'),
('20260428030802'),
('20260428030801');

