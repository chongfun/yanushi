module Accounting
  module LifecycleSupport
    private

      def reverse_entry!(journal_entry:, occurred_on:, description: nil)
        result = if description.present?
          Accounting::ReverseEntryService.call(journal_entry: journal_entry, occurred_on: occurred_on, description: description)
        else
          Accounting::ReverseEntryService.call(journal_entry: journal_entry, occurred_on: occurred_on)
        end

        if result.success?
          [ result.value!.data[:journal_entry], nil ]
        else
          [ nil, result ]
        end
      end
  end
end
