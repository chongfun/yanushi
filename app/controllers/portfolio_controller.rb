class PortfolioController < ApplicationController
  def show
    properties = authenticated_user.properties.order(:address).includes(rentable_units: :tenancies).to_a
    all_tenancies = properties.flat_map { |p| p.rentable_units.flat_map { |u| u.tenancies.to_a } }
    balances = Accounting::TenancyBalancesQuery.call(tenancies: all_tenancies)
    @rows = Dashboards::OverviewQuery.property_rows(props: properties, balances: balances)
  end
end
