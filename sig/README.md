# RBS Signatures

This directory contains the type signatures used by [Steep](https://github.com/soutaro/steep) for static type checking.

## Directory Structure

| Directory | Ownership | Description |
|-----------|-----------|-------------|
| `sig/app/` | Hand-written | Application code signatures, laid out like `app/` |
| `sig/shims/` | Hand-written | Narrow local signatures for Rails, gems, or dynamic APIs not covered by collection signatures |
| `sig/rbs_rails/` | Generated | Rails-aware signatures for models and route helpers (via `rbs_rails`). Don't edit these, because regenerating overwrites them |

## Quick Start

### Running Type Checks

```bash
# Full type check (also runs in CI)
bundle exec steep check
```

This also reports errors in the signatures themselves. `rbs validate` isn't part of the checks: it stops on a duplicate `IPAddr#as_json` in the downloaded ActiveSupport signatures before it finishes with this app's.

### Editor Integration (LSP)

Steep provides an LSP server for real-time type feedback in editors:

```bash
# Start the language server (VS Code, Neovim, etc.)
bundle exec steep langserver
```

**VS Code**: Install the [Steep extension](https://marketplace.visualstudio.com/items?itemName=soutaro.steep-vscode) for inline type errors, hover documentation, and completion.

**Neovim/other editors**: Configure your LSP client to use `bundle exec steep langserver` as the language server command.

### Strictness

The `Steepfile` uses Steep's `strict` diagnostics. Its default diagnostics only hint at a mismatched assignment, an undeclared instance variable, or an expression whose type can't be found, so `steep check` passes over them. Under `strict` they fail the check.

## Adding Signatures for New Code

### 1. Scaffold a starting point

Use `rbs prototype` to generate initial RBS from Ruby source:

```bash
bundle exec rbs prototype rb app/services/my_domain/my_service.rb \
  > sig/app/services/my_domain/my_service.rbs
```

### 2. Refine the output

Prototyped signatures are a starting point, not a finished product. Review and refine:

- Add precise types for `.call` / `#call` method signatures
- Type initializer params and return values
- Use `untyped` sparingly at gem boundaries, but prefer concrete types for app-owned code
- Type a relation as the model's `relation` alias, like `Charge::relation`. It covers a chain that starts from the class and one that starts from an association.
- Declare every instance variable that the class assigns
- Add nilability annotations where appropriate

A service class names the data that it hands back, and its methods return the union of the two results:

```ruby
type data = { charge: Charge, journal_entry: JournalEntry }

def self.call: (...) -> (ServiceResult::succeeded[data] | ServiceResult::failed)
```

- After `success?` or `failure?`, Steep knows which one it has, so `result.value!.data[:charge]` is a `Charge` and `result.failure.error` is a `String`.
- Write the union out each time. Steep doesn't narrow a type alias.
- In the Ruby code, end the first line of `ServiceResult.success(...)` with `#$ data` when it's given a hash literal. Without it, Steep reads the hash as `Hash[Symbol, Charge | JournalEntry]`.
- A failure's data is always a `ServiceResult::failure_data`, because one service can pass on another's failure. Add a key there when a service starts to return a new record with its failure.

Type what a service accepts by what its callers send it:

- A date is a `DateParser::input` and a dollar amount is a `MoneyParser::input`. Both cover a form field's string as well as a Ruby value.
- An argument that defaults to `:not_set` says so, like `?memo: (String | :not_set)?`. Check it with `raw_memo == :not_set`. Where Steep doesn't narrow that, because the other type defines its own `==`, use `raw_unit.is_a?(Symbol)`. For a `DateParser::input`, use `Symbol === raw_date`, because ActiveSupport types one of its classes' `is_a?` as untyped.
- A controller's `*_params` method returns `form_fields`, so each field reads as `String?`.
- Attributes that go straight to a record are `form_attributes`, and each value in them is a `form_value`. When the service reads them itself, name the keys as a record type and assign the symbolized hash to it with `# : attributes`.

A form object in `app/forms/` sits between a controller and a service. The forms in `Receipts` and `Expenses` are the examples:

- The form keeps the submitted values, finds the records they name inside one entity, calls the service, and puts each error on its field. The controller reads params, calls `save`, and renders.
- Rules about what can be saved stay in the models and services. A service names the field that a failure is about with `ServiceResult.failure(..., field: :payer_party_id)`. A failure that names none goes on the form as a whole.
- `save` returns the record, or `nil` with the reasons in `errors`, so its type is `() -> Receipt?`.
- `attribute` defines methods that Steep can't see. Declare each one as an `attr_accessor` with the type it casts to. A value that the service parses, like an amount or a date, has no cast, so type it as the parser's `input`.
- Rows that are saved together with the form, like the lines of a split expense, each get a small form of their own. `Expenses::LineForm` holds one line as typed, and `Expenses::BaseForm` holds the list.

### 3. Check the Steepfile

The `Steepfile` checks whole directories, like `app/services`, so a new file in one of them needs no change. Add a line only for a new directory directly under `app/`:

```ruby
check "app/policies"
```

### 4. Verify

```bash
bundle exec steep check
```

## Maintenance

### After Schema Migrations or Route Changes

Regenerate Rails model and route helper signatures:

```bash
bin/rails rbs_rails:all
```

Then verify the regenerated output:

```bash
bundle exec steep check
```

Commit the regenerated files as they come. `config/rbs_rails.rb` leaves out Active Storage's own models, which the collection signatures already cover.

`rbs_rails` only sees a scope that the model's own file declares. A scope that a concern adds goes in `sig/app/` instead, as `LedgerPostable::Scopes` does in `sig/app/models/concerns/ledger_postable.rbs`. A model that includes `LedgerPostable` needs these lines in its own signature, with `CorrectableScopes` in place of `Scopes` if it passes `correctable: true`:

```ruby
extend LedgerPostable::Scopes[ActiveRecord_Relation]

module GeneratedRelationMethods
  include LedgerPostable::Scopes[ActiveRecord_Relation]
end
```

> **PR review checklist**: If a PR includes a migration or changes routes, verify that `rbs_rails` signatures have been regenerated.

### After Gem Updates

Refresh third-party collection signatures:

```bash
bundle exec rbs collection install
```

### Shim Conventions

- Keep shims small and focused on the specific API gap they fill.
- Add a comment at the top of each shim explaining why it exists and what upstream gap it covers.
- Type the methods that this app calls, not the whole gem.
- When the gem's signature has the method but returns `untyped`, add the typed overload and end it with `| ...`, so that every other call keeps the gem's signature.
- Mirror runtime constant names exactly. For dry-monads results, use `Dry::Monads::Result::Success` and `Dry::Monads::Result::Failure`; the top-level `Dry::Monads::Success` and `Dry::Monads::Failure` constants are not defined at runtime.
- When upstream RBS support improves, remove the corresponding shim.

## Known Limitations

- **Dry gem typing** is approximate. `dry-monads`, `dry-struct`, and `dry-types` use heavy metaprogramming that RBS cannot express precisely. The shims in `sig/shims/dry_*.rbs` cover the methods used by `ServiceResult` and `IngestionResult` but do not model the full Dry DSL.
- **Grouped and plucked queries** return `untyped`, because `group` and `pluck` can return any shape. Name the shape where the query ends, like `.sum(:amount_cents) # : Hash[Integer, Integer]`.
- **Frozen constants** lose their declared type while they are built, so a hash of tuples or records needs its `.freeze` on the next line, as `NavigationHelper::PRIMARY_ITEMS` does.
- **A bare `params[...]`** is `untyped`, because a request can send any shape. Name the type where the value is first read, like `raw_year = parsed_params[:year] # : (Integer | String)?`.
- **`rescue => e`** leaves `e` as `untyped`. `rescue SomeError => e` types it.
- **A rolled back `transaction` or `with_lock`** returns `nil` at runtime, but its signature returns the block's type. Handle the rollback before you use the result.
- **`LedgerPostable` and `HasMoneyAttribute`** define methods while a class loads, so their class macros use `untyped`.
- **`prawn` and `hexapdf`** are typed only for the calls that this app makes. Raw PDF dictionary entries stay `untyped`.
