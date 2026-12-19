class DashboardsController < ApplicationController
  def index
    @overview = Dashboards::OverviewQuery.call(entity: current_entity)
  end
end
