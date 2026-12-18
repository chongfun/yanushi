require "rails_helper"

RSpec.describe "Database schema column types" do
  let(:connection) { ActiveRecord::Base.connection }
  let(:application_tables) do
    connection.tables - %w[schema_migrations ar_internal_metadata]
  end

  it "uses bigint for all *_id foreign key columns" do
    non_bigint_fks = []

    application_tables.sort.each do |table|
      connection.columns(table).each do |column|
        next unless column.name.end_with?("_id")
        next if column.sql_type == "bigint"

        non_bigint_fks << "#{table}.#{column.name} (#{column.sql_type})"
      end
    end

    expect(non_bigint_fks).to be_empty
  end

  it "uses timestamp with time zone (timestamptz) for all *_at columns" do
    non_tz_columns = []

    application_tables.sort.each do |table|
      connection.columns(table).each do |column|
        next unless column.name.end_with?("_at")
        next if column.sql_type.include?("with time zone")

        non_tz_columns << "#{table}.#{column.name} (#{column.sql_type})"
      end
    end

    expect(non_tz_columns).to be_empty
  end
end
