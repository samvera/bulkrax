![Test Suite](https://github.com/samvera/bulkrax/actions/workflows/test.yml/badge.svg)
![Test Suite](https://github.com/samvera/bulkrax/actions/workflows/lint.yml/badge.svg)
# Bulkrax
Bulkrax is a batteries included importer for Samvera applications. It currently includes support for OAI-PMH (DC and Qualified DC) and CSV out of the box. It is also designed to be extensible, allowing you to easily add new importers in to your application or to include them with other gems. Bulkrax provides a full admin interface including creating, editing, scheduling and reviewing imports.

## Installation

### Rails compatibility

Existing Hyrax integration tests retain Rails 6.1 compatibility. Rails 8.1 is
tested independently with a minimal Rails application: engine boot, routes,
engine migrations, and persisted JSON/YAML serialization. This smoke coverage
unblocks a subsequent Hyrax upgrade; it does **not** claim that current Hyrax
releases support Rails 8.1, or exercise repository-backed import/export workflows.

Run the standalone smoke suite from the Bulkrax checkout with a separate bundle:

```bash
BULKRAX_WITH_HYRAX=false RAILS_GEM_VERSION='~> 8.1.0' BUNDLE_PATH=vendor/rails81 bundle install
BULKRAX_WITH_HYRAX=false RAILS_GEM_VERSION='~> 8.1.0' BUNDLE_PATH=vendor/rails81 bundle exec rspec spec/rails_compat
```

Hyrax remains enabled by default for the existing integration suite. Resolve the
bundle again when switching modes; do not reuse a frozen lockfile from the other
mode. Rails 8.1 requires Ruby 3.2 or newer and SQLite 2.1 or newer for this smoke app.

### Without Hyrax

An application without Hyrax can use Bulkrax by supplying its own object
factory; see [Using Bulkrax without Hyrax](https://github.com/samvera/bulkrax/wiki/Using-Bulkrax-without-Hyrax)
for what it needs. Bulkrax releases after 8.3 have not been fully tested this way, so
bugs may remain. The specs in `spec/without_hyrax` cover only CSV imports and
exports of works in the same minimal Rails application, through a stand-in object
factory: creating and updating works, relating parent and child works, and
exporting the works an importer created or every work. They do not cover other
parsers, collections, file sets, or a repository such as Fedora and Solr. CI runs
them on Rails 7.0 and 8.1.

```bash
BULKRAX_WITH_HYRAX=false RAILS_GEM_VERSION='~> 7.0.8' BUNDLE_PATH=vendor/rails70 bundle install
BULKRAX_WITH_HYRAX=false RAILS_GEM_VERSION='~> 7.0.8' BUNDLE_PATH=vendor/rails70 bundle exec rspec spec/without_hyrax
```

Set `RAILS_GEM_VERSION='~> 8.1.0'` to run them on Rails 8.1. Ruby 3.3.0 cannot
load Rails 8.1; use Ruby 3.2, or 3.3.1 or newer.

### Install Generator

Add this line to your application's Gemfile:

```ruby
gem 'bulkrax'
# or if using from github
gem 'bulkrax', git: 'https://github.com/samvera/bulkrax.git', branch: 'main'
```

And then execute:
```bash
$ bundle install
$ rails generate bulkrax:install
$ rails db:migrate
```

If using Sidekiq, set up queues for `import` and `export`.

### Permissions

Add Bulkrax's rules to your application's `app/models/ability.rb`:

```ruby
include Bulkrax::AbilityBehavior
self.ability_logic += [:bulkrax_default_abilities]

def can_import_works?
  can_create_any_work?
end

def can_export_works?
  can_create_any_work?
end

def can_admin_importers?
  current_user.admin?
end

def can_admin_exporters?
  current_user.admin?
end
```

Replace the example predicates with your application's policy. By default, all
four return `false`; permitted users manage only their own importers and
exporters, while the admin predicates grant access to all records. Ensure
existing importers and exporters have an owner (`user_id`).

### Bundle errors on ARM

If posix-spawn is failing to bundle on an ARM based processor, try the following

`bundle config build.posix-spawn --with-cflags="-Wno-incompatible-function-pointer-types"`

Then rebundle. See https://github.com/rtomayko/posix-spawn/issues/92

### Manual Installation

Add this line to your application's Gemfile:

```ruby
gem 'bulkrax'
```

And then execute:
```bash
$ bundle install
$ rails db:migrate
```

Mount the engine in your routes file

```ruby
mount Bulkrax::Engine, at: '/'
```

If using Sidekiq, set up queues for `import` and `export`.

```ruby
# in config/sidekiq.yml
:queues:
  - default
  - import # added
  - export # added
  # your other queues ...
```

```ruby
# in app/assets/javascripts/application.js - before //= require_tree .
//= require bulkrax/application
```

```ruby
# in app/assets/stylesheets/application.css - before *= require_self
*= require 'bulkrax/application'
```

You'll want to add an initializer to configure the importer to your needs:

```ruby
# config/initializers/bulkrax.rb
Bulkrax.setup do |config|
  # some configuration
end
```

The [configuration guide](https://github.com/samvera/bulkrax/wiki/Configuring-Bulkrax) provides detailed instructions on the various available configurations.

Example:

```
Bulkrax.setup do | config |
  # If the work type isn't provided during import, use Image
  config.default_work_type = 'Image'

  # Setup a field mapping for the OaiDcParser
  # Your application metadata fields are the key
  #   from: fields in the incoming source data
  config.field_mappings = {
    "Bulkrax::OaiDcParser" => {
      "contributor" => { from: ["contributor"] },
      "creator" => { from: ["creator"] },
      "date_created" => { from: ["date"] },
      "description" => { from: ["description"] },
      "identifier" => { from: ["identifier"] },
      "language" => { from: ["language"], parsed: true },
      "publisher" => { from: ["publisher"] },
      "related_url" => { from: ["relation"] },
      "rights_statement" => { from: ["rights"] },
      "source" => { from: ["source"], source_identifier: true },
      "subject" => { from: ["subject"], parsed: true },
      "title" => { from: ["title"] },
      "resource_type" => { from: ["type"], parsed: true },
      "remote_files" => { from: ["thumbnail_url"], parsed: true }
    }
  }
end
```

## Configuring Import Work Types

An Import needs to know what Work Type to create. The importer looks for:

1) An incoming metadata field mapped to 'model'
2) An incoming metadata field mapped to 'work_type'

If it does not find either of these, or the data they contain is not a valid Work Type in the repository, the `default_work_type` will be used.

The install generator sets `default_work_type` to the first Work Type returned by `Hyrax.config.curation_concerns` (stringified), but this can be overwritten by setting `default_work_type` in `config/initializer/bulkrax.rb` as shown above.

## Configuring Field Mapping

It's unlikely that the incoming import data has fields that exactly match those in your repository. Field mappings allow you to tell bulkrax how to map field in the incoming data to a field in your application.

By default, a mapping for the OAI parser has been added to map standard oai_dc fields to Hyrax basic_metadata. The other parsers have no default mapping, and will map any incoming fields to Hyrax properties with the same name. Configurations can be added in `config/initializers/bulkrax.rb`

Configuring field mappings is documented in the [Bulkrax Configuration Guide](https://github.com/samvera/bulkrax/wiki/Configuring-Bulkrax).

## Importing Files

* The BagIt Parser will import files in the data folder of the bag.
* The CSV folder will import files in columns named file (located local to the import csv file in a folder called files) or remote_files (where urls are supplied).
* The OAI parser will import a thumbnail_url specified during import. The URL may name fields from each harvested record; see [OAI thumbnail URLs](#oai-thumbnail-urls).
* The XML Parser is not configured to import files by default. To configure URL import, map an incoming element to the remote_files Hyrax property. To map local files for import, we suggest utilizing the `HasLocalProcessing` class injected by the generator.

For example:

```
module Bulkrax::HasLocalProcessing
  def add_local
    parsed_metadata['file'] = image_paths
  end

  # Files are in a folder called files, relative to the import file
  #  with a sub-folder that matches the system_identifier_field
  def image_paths
    import_path = importerexporter.parser_fields['import_file_path']
    import_path = File.dirname(import_path) if File.file?(import_path)
    real_path = File.join(import_path, 'files', "#{parsed_metadata[Bulkrax.system_identifier_field].first}")
    Dir.glob(real_path)
  end
end

```

## OAI thumbnail URLs

An OAI importer's **Thumbnail URL** setting is data, not code. It is used exactly as written, or it can
name values from each harvested record:

```
https://images.example.org/thumb/{field:dc:identifier}
https://images.example.org/thumb?cover={field:dc:identifier}&label={field:dc:title}
https://images.example.org/thumb/{header:identifier}
```

* `{field:NAME}` reads the record's metadata; `{header:NAME}` reads the OAI header, so a metadata
  identifier cannot be confused with the header's. The header fields are `identifier`, `datestamp`,
  `setSpec` and `status`.
* `NAME` is the element name as written in the feed (for example `dc:identifier`), for any scalar
  element in the record, however deeply nested and whatever the schema. The importer's field mappings
  are not involved. Names must resolve to a single XML namespace (or no namespace). Prefixes that
  name the same namespace are aliases; a bare name (`identifier`) shared by distinct namespaces
  needs an unambiguous prefix. For a repeated field, the first nonblank value in document order is used.
* A name may only appear in a path segment or a query value. The scheme, host and port must be
  literal, and the scheme must be `http` or `https`. Each value is URL encoded once for the component
  it lands in, so feed text cannot add URL delimiters or change where the thumbnail is fetched from.
* Every setting is checked as a URL, whether or not it names a field. A plain URL must be a valid
  `http` or `https` URL - other schemes (`file:`, `ftp:`, `javascript:`, `data:`), host-relative
  paths and malformed URLs are rejected rather than passed along as a thumbnail URL. A valid plain
  URL is used byte for byte; nothing is normalized or re-encoded for you.
* The URL authority (host and optional port) must be followed by `/`, `?`, `#`, or nothing at all.
  Bulkrax rejects stray whitespace at this boundary rather than inferring a path.
* Values are substituted in a single pass and are never read back as a selector. Optional text
  transforms run left to right before URL encoding. They do not evaluate Ruby, patterns, or expressions.
* If the record has no nonblank value for a name, or a bare local name is ambiguous for that record,
  that record is imported without a thumbnail and the reason is logged. The rest of the harvest is
  unaffected.
* A malformed setting - a bad selector, a selector outside a path segment or query value, or the ERB
  syntax earlier versions evaluated - fails the entry with a message telling the operator what to
  change. Validation happens every time the URL is rendered, so saved and scheduled importers cannot
  bypass it.

### Optional text transforms

Add a transform to a selector with `|`, for example
`{header:identifier | split(":", -1) | downcase}` turns `oai:archive:MS42` into `ms42`.
Arguments are double-quoted strings (with JSON string escapes), except for the split position.

| Transform | Behavior |
| --- | --- |
| `split(":", 2)` | Split on literal text and select a piece: `1` is the first, `-1` is the last, and `0` is invalid. Empty pieces count as positions. |
| `downcase` | Lowercase the value. IDs retain their original case unless explicitly transformed. |
| `remove_prefix("local:")` | Remove one exact leading match, if present. |
| `remove_suffix(".tif")` | Remove one exact trailing match, if present. |
| `replace(" ", "-")` | Replace every exact occurrence with literal text. |

An empty split separator or replacement search string is invalid. An out-of-range split position
or a blank result skips that record's thumbnail. A selector allows at most eight transforms,
128 bytes per quoted argument, and 16 KiB for each intermediate field value.

### Migrating an existing OAI importer

Earlier versions evaluated this setting as an ERB template, for example
`http://commons.ptsem.edu/?cover=<%= identifier.split(':').last %>&size=L`. Those settings are now
rejected, and so are settings that are not valid `http`/`https` URLs, which earlier versions passed
along as written. An OAI importer that still has one will fail its entries until it is changed.
**Before you resume a scheduled OAI import, migrate or clear the setting:**

1. Edit the importer and replace the ERB with a plain URL or with `{field:NAME}` / `{header:NAME}`
   selectors. Clear the field if the importer does not need a thumbnail.
2. If the old template used `identifier.split(':').last`, use
   `{header:identifier | split(":", -1)}`. Confirm the new selector against your feed, especially if
   an identifier can end with the delimiter.
3. Check that the setting is an `http` or `https` URL whose host is followed by `/`, `?`, `#`, or
   nothing - a `file:`/`ftp:` URL, a bare `images.example.org/thumb.png`, or a stray space after the
   host is now rejected.
4. Re-run one record and confirm the thumbnail attached as expected.

Saved settings are never rewritten for you, and nothing is validated at save time: an unmigrated
importer keeps its old setting and fails its entries each time it runs.

`Bulkrax::OaiEntry#context`, which existed only to supply the ERB binding, has been removed. An
application that called or overrode it should read what it needs from `record` instead.

## Customizing Bulkrax

For further information on how to extend and customize Bulkrax, please see the [Bulkrax Customization Guide](https://github.com/samvera/bulkrax/wiki/Customizing-Bulkrax).

## How it Works
Once you have Bulkrax installed, you will have access to an easy to use interface with which you are able to create, edit, delete, run, and re-run imports and exports.

Imports can be scheduled to run once or on a daily, monthly or yearly interval.

Import and export is available to admins via the Importers tab on the dashboard. Export currently supports CSV only.

### View List of Importers
From the admin dashboard, select the "Importers" tab. You will see a list of previously created importers with details of last run, next run, number of records enqueued and processed, failures, deleted upstream records, and total records. From this page you can create a new importer, edit an importer or delete an importer.

### View List of Exporters
From the admin dashboard, select the "Exporters" tab. You will see a list of previously created exporters with details of last run, number of records enqueued and processed, failures, deleted upstream records, and total records. From this page you can create a new exporter, edit an exporter or delete an exporter.

### Create an Importer or Exporter
To create a new importer, select the "New" button on the Importers or Exporters page and complete the form. Name and, for Importer, Administrative set are required. When you select a parser, you will see a set of specific fields to complete.

### Edit an Importer or Exporter
To edit an importer or exporter, select the edit icon (pencil) and complete the form.

### Delete and Importer or Exporter
To delete an importer or exporter, select the delete (x) icon.

### Downloading an export
Once your the exporter has run, a download icon will appear on the exporters menu page.

## Compatibility

* Ruby 2.7 or newer is required
* Hyrax 2.3 or newer is required

## Translations

The [i18n-tasks gem](https://github.com/glebm/i18n-tasks) is a static analysis tool that helps manage Rails locale files. It scans the codebase for calls to `t()` and `I18n.t()` and creates a list of all the translation keys then compares that list against what actually exists in the locale files.

Useful commands:
- `bundle exec i18n-tasks` - a list of all tasks
- `i18n-tasks health` - check for unused keys and files that need formatting
- `i18n-tasks normalize` - sort and auto-format
- `i18n-tasks translate-missing` - creates missing translations; **NOTE**: requires a service such as Google Translate

## Contributing
If you're working on a PR for this project, create a feature branch off of `main`.

This repository follows the [Samvera Community Code of Conduct](https://samvera.atlassian.net/wiki/spaces/samvera/pages/405212316/Code+of+Conduct) and [language recommendations](https://github.com/samvera/maintenance/blob/master/templates/CONTRIBUTING.md#language).  Please ***do not*** create a branch called `master` for this repository or as part of your pull request; the branch will either need to be removed or renamed before it can be considered for inclusion in the code base and history of this repository.

See
[CONTRIBUTING.md](https://github.com/samvera/bulkrax/blob/main/CONTRIBUTING.md)
for contributing guidelines.

We encourage everyone to help improve this project.  Bug reports and pull requests are welcome on GitHub at https://github.com/samvera/bulkrax. For guided import bugs, use the [Guided import bug report](https://github.com/samvera/bulkrax/issues/new?template=guided_import_bug_report.md) template.

This project is intended to be a safe, welcoming space for collaboration, and contributors are expected to adhere to the [Contributor Covenant](https://contributor-covenant.org) code of conduct.

### Running tests
- The tests use sqlite as the database, so no extra dependencies are required. 
- Ensure you are using a supported version of Ruby (`ruby -v` should be greater or equal to 2.7) 
- If you are using a ruby version earlier than 3.0.0, install bundler explicitly (newer versions of ruby will automatically install an appropriate bundler version)
```bash
/path/to/ruby/install/bin/gem install bundler -v '~> 2.4.0'
```
- Decide on your version of Hyrax & Rails to test against and export it to your environment, then bundle install. The Hyrax version should be greater or equal to 2.3.

You can find version combinations that should work in [.github/workflows/test.yml](.github/workflows/test.yml)

If you have previously bundle installed with a different combination of versions, you may need to remove your Gemfile.lock `rm Gemfile.lock`

```bash
export RAILS_GEM_VERSION="~> 7.2"
export HYRAX_VERSION="~> 5.2"
bundle install
```
- Run the test migrations
```bash
bundle exec bin/rails db:migrate RAILS_ENV=test
```
- Run the tests
```bash
bundle exec rspec
```

- Run the style checker / linter
```bash
bundle exec rubocop
```

## Questions
Questions can be sent to support@notch8.com. Please make sure to include "Bulkrax" in the subject line of your email.


## License
The gem is available as open source under the terms of the [Apache 2.0 License](https://opensource.org/licenses/Apache-2.0).
