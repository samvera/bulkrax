# CSV Architecture

## Overview

CSV template generation and validation are implemented as concerns on `CsvParser`, supported by a set of focused service classes under `Bulkrax::CsvTemplate::` and callable validator modules under `Bulkrax::CsvRow::`.

## Public API

### Template Generation

```ruby
CsvParser.generate_template(models: 'all', output: 'file', admin_set_id: 'default')
# => String (file path)

CsvParser.generate_template(models: ['GenericWork'], output: 'csv_string')
# => String (CSV content)
```

### Validation

```ruby
result = CsvParser.validate_csv(csv_file: csv_file, zip_file: zip_file, admin_set_id: 'default')
```

Returns:

```ruby
{
  headers: [...],              # Column names in CSV
  missingRequired: [...],      # [{model: 'Work', field: 'title'}, ...]
  unrecognized: {              # Unrecognized columns mapped to spell-check suggestions
    'creatir' => 'creator',
    'unknwon' => nil
  },
  rowCount: 247,
  isValid: true,
  hasWarnings: false,
  rowErrors: [...],            # Row-level errors from CsvRow:: validators
  collections: [...],
  works: [...],
  fileSets: [...],
  totalItems: 247,
  notices: [...]               # File-level notices, e.g. files referenced but no ZIP
}
```

**Rights Statement Special Case:** When the only missing required field is `rights_statement`, `assemble_result` reports the CSV as valid with a warning (rather than invalid). This supports workflows where rights statements are assigned on the next step via the default rights statement selector.

## Architecture

### Template Generation

```
CsvParser.generate_template
  └── CsvParser::CsvTemplateGeneration (concern)
        └── TemplateContext
              ├── CsvTemplate::MappingManager   - Field mapping resolution
              ├── CsvTemplate::FieldAnalyzer    - Schema introspection (cached per model)
              ├── CsvTemplate::ModelLoader      - Loads model classes through FactoryClassFinder.resolve
              └── CsvTemplate::CsvBuilder       - Writes CSV file or string
                    ├── CsvTemplate::RowBuilder       - Creates header, explanation, and data rows
                    │     ├── CsvTemplate::ValueDeterminer    - Sample cell values
                    │     └── CsvTemplate::ExplanationBuilder - Field descriptions
                    ├── CsvTemplate::ColumnBuilder    - Assembles valid column list
                    │     ├── CsvTemplate::ColumnDescriptor   - Core column definitions
                    │     └── CsvTemplate::SplitFormatter     - Multi-value delimiter descriptions
                    ├── CsvTemplate::SchemaAnalyzer   - Property extraction from model schemas
                    └── CsvTemplate::FilePathGenerator - Default output paths
```

### Validation

```
CsvParser.validate_csv
  └── CsvParser::CsvValidation (concern)
        ├── CsvEntry.read_data              - CSV parsing with blank-row filtering
        ├── CsvTemplate::MappingManager     - Resolve column names from field mappings
        ├── CsvTemplate::FieldAnalyzer      - Required fields, controlled vocab per model
        ├── CsvTemplate::ColumnBuilder      - Valid headers for comparison
        ├── ZipPlacementPlanner             - Where each zip entry lands after extraction
        ├── Bulkrax.csv_row_validators      - Array of callable row validators
        │     ├── CsvRow::MissingSourceIdentifier
        │     ├── CsvRow::DuplicateIdentifier
        │     ├── CsvRow::ParentReference
        │     ├── CsvRow::ChildReference
        │     ├── CsvRow::CircularReference
        │     ├── CsvRow::RequiredValues
        │     ├── CsvRow::ControlledVocabulary
        │     ├── CsvRow::FileReference
        │     ├── CsvRow::DeleteRecord
        │     ├── CsvRow::Visibility
        │     ├── CsvRow::FileSetFiles
        │     └── CsvRow::TrueFalseValues
        └── DidYouMean::SpellChecker        - Suggestions for unrecognized columns
```

### Key Detail: CSV Parsing

`CsvParser::CsvValidation` uses `CsvEntry.read_data` (not `CSV.read`) to parse the uploaded file. This ensures blank rows are filtered in the same way as a real import, so `rowCount` and field extraction match what the importer will actually process.

Rows are `CSV::Row` objects with symbol-keyed headers. Field access uses the symbol key directly (e.g. `row[:source_identifier]`). `raw_row` is built via `row.to_h.transform_keys(&:to_s)`.

## File Locations

### Concerns

| File | Purpose |
|------|---------|
| `app/parsers/concerns/bulkrax/csv_parser/csv_template_generation.rb` | `generate_template` + `TemplateContext` |
| `app/parsers/concerns/bulkrax/csv_parser/csv_validation.rb` | `validate_csv` |

### CsvTemplate:: Service Classes

| File | Purpose |
|------|---------|
| `app/services/bulkrax/csv_template/mapping_manager.rb` | Field mapping resolution |
| `app/services/bulkrax/csv_template/field_analyzer.rb` | Schema introspection (cached) |
| `app/services/bulkrax/csv_template/schema_analyzer.rb` | Property extraction from model schemas |
| `app/services/bulkrax/csv_template/model_loader.rb` | Load and validate model classes |
| `app/services/bulkrax/csv_template/column_builder.rb` | Assemble valid column list |
| `app/services/bulkrax/csv_template/column_descriptor.rb` | Core column names and descriptions |
| `app/services/bulkrax/csv_template/csv_builder.rb` | Generate CSV file or string |
| `app/services/bulkrax/csv_template/row_builder.rb` | Header, explanation, and data rows |
| `app/services/bulkrax/csv_template/value_determiner.rb` | Sample cell values |
| `app/services/bulkrax/csv_template/explanation_builder.rb` | Field help text |
| `app/services/bulkrax/csv_template/split_formatter.rb` | Multi-value delimiter descriptions |
| `app/services/bulkrax/csv_template/file_path_generator.rb` | Default output file paths |

### CsvRow:: Validator Modules

| File | Category | Severity |
|------|----------|----------|
| `app/validators/bulkrax/csv_row/missing_source_identifier.rb` | `missing_source_identifier` | error |
| `app/validators/bulkrax/csv_row/duplicate_identifier.rb` | `duplicate_source_identifier` | error |
| `app/validators/bulkrax/csv_row/duplicate_identifier.rb` | `existing_source_identifier` | warning |
| `app/validators/bulkrax/csv_row/duplicate_identifier.rb` | `remove_and_rerun_record` | warning |
| `app/validators/bulkrax/csv_row/duplicate_identifier.rb` | `existing_record_model_mismatch` | error |
| `app/validators/bulkrax/csv_row/duplicate_identifier.rb` | `existing_record_id_not_found` | error |
| `app/validators/bulkrax/csv_row/delete_record.rb` | `delete_record` | warning |
| `app/validators/bulkrax/csv_row/delete_record.rb` | `delete_record_not_found` | error |
| `app/validators/bulkrax/csv_row/parent_reference.rb` | `invalid_parent_reference` | error |
| `app/validators/bulkrax/csv_row/child_reference.rb` | `invalid_child_reference` | error |
| `app/validators/bulkrax/csv_row/parent_reference.rb`, `child_reference.rb` | `deleted_record_reference` | error |
| `app/validators/bulkrax/csv_row/circular_reference.rb` | `circular_reference` | error |
| `app/validators/bulkrax/csv_row/required_values.rb` | `missing_required_value` | error |
| `app/validators/bulkrax/csv_row/required_values.rb` | `default_work_type_used` | warning |
| `app/validators/bulkrax/csv_row/controlled_vocabulary.rb` | `invalid_controlled_value` | error |
| `app/validators/bulkrax/csv_row/file_reference.rb` | `missing_file_reference` | error |
| `app/validators/bulkrax/csv_row/visibility.rb` | `unknown_visibility` | error |
| `app/validators/bulkrax/csv_row/visibility.rb` | `unknown_visibility_during_embargo`, `unknown_visibility_during_lease` | error |
| `app/validators/bulkrax/csv_row/visibility.rb` | `past_embargo_date`, `past_lease_date` | error |
| `app/validators/bulkrax/csv_row/visibility.rb` | `invalid_embargo_date`, `invalid_lease_date` | error |
| `app/validators/bulkrax/csv_row/visibility.rb` | `unknown_collection_visibility` | error |
| `app/validators/bulkrax/csv_row/file_set_files.rb` | `more_than_one_file` | error |
| `app/validators/bulkrax/csv_row/true_false_values.rb` | `invalid_true_false` | error |

### Related Files

| File | Purpose |
|------|---------|
| `app/controllers/bulkrax/guided_imports_controller.rb` | Calls `CsvParser.validate_csv`, delegates to `StepperResponseFormatter` |
| `app/controllers/bulkrax/importers_controller.rb` | Calls `CsvParser.generate_template` for template download |
| `app/services/bulkrax/stepper_response_formatter.rb` | Formats validation results for the stepper UI |
| `app/services/bulkrax/zip_placement_planner.rb` | Plans where zip entries land; shared by import's unzip and `CsvRow::FileReference` |

## Configuration

### csv_row_validators

`Bulkrax.csv_row_validators` is an array of callable objects (modules/classes responding to `.call`). Each is called once per row during validation.

Default value (set in `lib/bulkrax.rb`):

```ruby
Bulkrax.csv_row_validators
# => [
#   Bulkrax::CsvRow::MissingSourceIdentifier,
#   Bulkrax::CsvRow::DuplicateIdentifier,
#   Bulkrax::CsvRow::ParentReference,
#   Bulkrax::CsvRow::ChildReference,
#   Bulkrax::CsvRow::CircularReference,
#   Bulkrax::CsvRow::RequiredValues,
#   Bulkrax::CsvRow::ControlledVocabulary,
#   Bulkrax::CsvRow::FileReference,
#   Bulkrax::CsvRow::DeleteRecord,
#   Bulkrax::CsvRow::Visibility,
#   Bulkrax::CsvRow::FileSetFiles,
#   Bulkrax::CsvRow::TrueFalseValues
# ]
```

### Adding a Custom Row Validator

Register a callable that responds to `.call(record, row_number, context)`:

```ruby
# config/initializers/bulkrax.rb
Bulkrax.config do |config|
  config.register_csv_row_validator(MyCustomRowValidator)
end
```

Or replace the array entirely:

```ruby
Bulkrax.config do |config|
  config.csv_row_validators = [MyValidator, AnotherValidator]
end
```

### CsvRow:: Callable Interface

Each validator receives:

| Parameter | Type | Description |
|-----------|------|-------------|
| `record` | Hash | Parsed row with `:source_identifier`, `:model`, `:parent`, `:children`, `:file` (the cell under the first file alias), `:file_values` (every file cell, numbered columns included), `:deleting` (the row's `delete` cell is true, as import reads it with `Bulkrax::TrueFalse`), `:rerunning` (the same for `remove_and_rerun`), `:raw_row` |
| `row_number` | Integer | 1-indexed row number (accounting for header row) |
| `context` | Hash | Shared validation context |

Context keys available to validators:

| Key | Type | Description |
|-----|------|-------------|
| `:errors` | Array | Append error hashes here |
| `:seen_ids` | Hash | `source_identifier => row_number` for duplicate detection |
| `:all_ids` | Set | All source identifiers in the CSV |
| `:field_metadata` | Hash | Per-model required and controlled vocab fields |
| `:mapping_manager` | `CsvTemplate::MappingManager` | Field mapping resolver |
| `:zip_plan` | `ZipPlacementPlanner::Plan`, nil | Paths that will exist under `files/` after extraction; nil when no ZIP was uploaded |
| `:find_existing_record` | Lambda, nil | Called with a `record`; returns nil when the import would create a record, else `{ field:, value:, record_id: }` naming the column that matched (`field` is nil for the source identifier) and the record's repository id, plus `missing: true` for an id that names no record, or `existing_model:` and `model:` for a record of another model; or `{ lookup_failed: true }` when the repository could not be searched, which says nothing about the record. Uses the importer's own lookup, `ObjectFactoryInterface.find_for_import` |
| `:deleted_ids` | Set | Source identifiers and ids of the rows this import deletes, and the repository id of each record a delete row matched. With data from an external source, an id that is also a row's source identifier is left out, since that value names the row. Import writes no relationship to them, so a reference to one is an error |

### Error Hash Structure

Each error appended to `context[:errors]` must follow this structure:

| Key | Type | Description |
|-----|------|-------------|
| `row` | Integer | 1-indexed row number |
| `source_identifier` | String | The record's source identifier |
| `severity` | String | `'error'` or `'warning'` |
| `category` | String | Machine-readable category |
| `column` | String | CSV column name affected |
| `value` | String | The cell value that triggered the issue |
| `message` | String | Human-readable description |
| `suggestion` | String\|nil | Actionable fix suggestion, or `nil` |

## Component Details

### MappingManager

Resolves Bulkrax field mappings between internal keys and CSV column names.

```ruby
manager = CsvTemplate::MappingManager.new
manager.mapped_to_key('work_type')       # => 'model'
manager.mapped_to_keys('author')         # => every key the header feeds, e.g. ['creator', 'contributor']
Bulkrax::FieldResolver.headers_for_field(manager.mappings, 'model')  # => ['work_type', 'model']
```

### FieldAnalyzer

Extracts and caches field metadata for model classes. Handles both Valkyrie (schema) and ActiveFedora (properties.keys) models.

```ruby
analyzer = CsvTemplate::FieldAnalyzer.new(mappings, admin_set_id)
analyzer.find_or_create_field_list_for(model_name: 'GenericWork')
# => { properties: [...], required_terms: ['title'], controlled_vocab_terms: [...] }
```

### ModelLoader

Loads the template's models by name, keeping each name `FactoryClassFinder.resolve` turns into a class, so the template uses the class import creates for that name. `determine_klass_for` is deprecated; call `FactoryClassFinder.resolve` instead. When `models` is empty or `'all'`, loads every model in `Hyrax.config.curation_concerns` plus the collection and file set models.

```ruby
loader = CsvTemplate::ModelLoader.new(['GenericWork', 'Collection'])
loader.models  # => ['GenericWork', 'Collection']

FactoryClassFinder.resolve('GenericWork')  # => GenericWork (class)
```

### ColumnBuilder

Assembles the full list of valid CSV columns for a set of models. Combines core columns from `ColumnDescriptor`, relationship columns (parents/children), and file columns. All names are resolved through `MappingManager`.

### ZipPlacementPlanner

Decides where each zip entry lands under the import's unzip directory, without extracting anything. Import's unzip code and validation use the same plan, so validation checks the same paths import will look for.

- `:primary_csv` (a zip uploaded on its own): the shallowest CSV is the metadata file, and every other entry goes under `files/`, relative to that CSV's folder.
- `:attachments_only` (a zip uploaded beside a CSV): every entry goes under `files/`, and a single top-level wrapper folder is stripped, unless the CSV's file cells name paths inside it (a zip of one file set's folder from an export, `fs1/a.jpg`, keeps `fs1`).

In either mode, the plan raises `Bulkrax::UnzipError` when two top-level names under `files/` differ only by spaces versus underscores, such as `x y.jpg` and `x_y.jpg`, because extraction would rename one onto the other. Validation shows the error, and import stops before extracting anything.

`CsvRow::FileReference` reports, per row, each referenced path that will not exist under `files/`. It matches the way import resolves a reference, both in the preflight check and when attaching each file: the path as written, or with spaces turned into underscores in its top-level name, the only one extraction renames (`CsvParser.file_reference_candidates`). Names inside a folder must match exactly.

### TemplateContext

The `TemplateContext` class (nested inside `CsvParser::CsvTemplateGeneration`) wires the template-generation components together. It holds the `all_models`, `mappings`, `field_analyzer`, and `mapping_manager` attributes that `CsvTemplate::ColumnBuilder` and others read during generation.
