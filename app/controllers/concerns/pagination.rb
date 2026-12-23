# Pages an index and sets the ivars that shared/_pagination reads.
module Pagination
  extend ActiveSupport::Concern

  PER_PAGE = 25

  private

    # Returns the requested page of the scope. A page past the end shows the last one.
    def paginate(scope)
      requested_page = [ params[:page].to_i, 1 ].max
      @per_page = PER_PAGE
      @total_count = scope.count
      @total_pages = @total_count.ceildiv(@per_page)
      @page = @total_pages.positive? ? [ requested_page, @total_pages ].min : requested_page

      scope.limit(@per_page).offset((@page - 1) * @per_page)
    end
end
