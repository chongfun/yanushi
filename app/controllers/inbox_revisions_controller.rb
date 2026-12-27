# Answers an open Inbox page that asks whether it missed a live update. A
# page misses one when the update is sent while the page is not subscribed,
# which happens during a page load and while a dropped connection is down.
class InboxRevisionsController < ApplicationController
  def show
    shown = Integer(params[:revision], exception: false)
    return head :bad_request if shown.nil?

    current = current_entity.inbox_revision
    return head :no_content if current <= shown

    render turbo_stream: turbo_stream.replace(
      "inbox_sync",
      partial: "imported_transactions/sync_target",
      locals: { revision: current, stale_recovery: true }
    )
  end
end
