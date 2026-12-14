# frozen_string_literal: true
module Bulkrax
  module ApplicationHelper
    def item_entry_path(item, e, opts = {})
      an_importer?(item) ? bulkrax.importer_entry_path(item.id, e.id, opts) : bulkrax.exporter_entry_path(item.id, e.id, opts)
    end

    def an_importer?(item)
      item.class.to_s.include?('Importer')
    end

    # The controllers and the API read params[:commit] as the action's English name, so the
    # submitted value must not follow the interface language
    def bulkrax_commit_button(action, label, **options)
      data = { disable_with: label }.merge(options.delete(:data) || {})
      button_tag(label, type: 'submit', name: 'commit', value: action, data: data, **options)
    end

    def file_style_options(parser, *styles)
      styles.map { |style| [t("bulkrax.importer.#{parser}.file_style.#{style}"), Bulkrax::Importer::FILE_STYLES.fetch(style)] }
    end

    def coderay(value, opts)
      CodeRay
        .scan(value, :ruby)
        .html(opts)
        .html_safe # rubocop:disable Rails/OutputSafety
    end
  end
end
