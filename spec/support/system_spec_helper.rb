require "capybara/selenium/driver_specializations/chrome_driver"

# Chrome 158+ rejects wildcard `origin: "*"` in CDP `Storage.clearDataForOrigin`,
# which Capybara 3.40.0 calls in `ChromeDriver#reset!` (teamcapybara/capybara#2865).
# Clear browser cookies directly and scope storage clearing to the Capybara server origin.
module CapybaraChrome158ResetFix
  private

    def execute_cdp(cmd, params = {})
      return super unless cmd == "Storage.clearDataForOrigin" && params[:origin] == "*"

      super("Network.clearBrowserCookies")
      return unless params[:storageTypes].to_s.include?("local_storage")

      origin = Capybara.current_session.server&.base_url
      super(cmd, { origin: origin, storageTypes: "local_storage" }) if origin
    end
end

Capybara::Selenium::Driver::ChromeDriver.prepend(CapybaraChrome158ResetFix)

# Waiting for the page to have drawn.
#
# Two frames, because the first is only scheduled by the call: the second
# callback cannot run until the first has been composited. That makes this a
# barrier for "the page has painted what it just laid out", which is what a
# caller wants after changing the viewport.
#
# It is not a remedy for lost input. Clicks go missing in this environment
# while frames are still arriving in milliseconds; see
# `spec/support/capybara_click_delivery.rb`.
module SystemFrameHelper
  def wait_for_animation_frame
    return unless page.driver.is_a?(Capybara::Selenium::Driver)

    page.evaluate_async_script(<<~JS)
      var done = arguments[0]
      requestAnimationFrame(function () { requestAnimationFrame(function () { done() }) })
    JS
  end
end

# Keeping the page focused.
#
# On GitHub's runners, Chrome's first page can report that its window has no
# focus. document.activeElement is then right, but the CSS `:focus` selector
# matches nothing, so a spec that checks `:focus` fails when it runs first.
# Focus emulation makes the page act as though its window is always focused.
module SystemPageFocusHelper
  def emulate_page_focus
    page.driver.browser.execute_cdp("Emulation.setFocusEmulationEnabled", enabled: true)
  end
end

# Window sizing for the browser-backed specs.
#
# A resize is asynchronous in two directions: the browser has to apply the new
# bounds and the page has to lay out and paint at the new size. Interacting in
# between reads a viewport that is about to change and clicks coordinates that
# are about to move, so every resize waits for the size the caller asked for
# and then for a frame drawn at it.
#
# Below 500px the window cannot be resized: macOS Chrome clamps a real window
# to a minimum width, so a 375px phone viewport has to come from CDP device
# emulation instead. Emulation is not a free substitute. `mobile: true` gives
# Chrome a visual viewport it may widen to fit content that overflows, so
# `window.innerWidth` grows to whatever the page is instead of staying at the
# size that was asked for. Every check of "does this page overflow" must
# therefore measure against `document.documentElement.clientWidth`, the layout
# viewport, which stays put; comparing scrollWidth to innerWidth is a
# tautology under emulation and passes no matter how wide the page gets.
module SystemWindowHelper
  def resize_window_to(width, height)
    return unless page.driver.is_a?(Capybara::Selenium::Driver)

    browser = page.driver.browser
    if width < 500 && browser.respond_to?(:execute_cdp)
      browser.execute_cdp(
        "Emulation.setDeviceMetricsOverride",
        width: width,
        height: height,
        deviceScaleFactor: 1,
        mobile: true
      )
      wait_for_emulated_size(width, height)
    else
      if browser.respond_to?(:execute_cdp)
        begin
          browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
        rescue StandardError
          nil
        end
      end
      browser.manage.window.resize_to(width, height)
      wait_for_window_size(width, height)
    end
    wait_for_animation_frame
  end

  private

    # The layout viewport, not `window.innerWidth`: see above, the visual
    # viewport is free to widen past the override.
    def wait_for_emulated_size(width, height)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + Capybara.default_max_wait_time

      loop do
        break if page.evaluate_script("[ document.documentElement.clientWidth, document.documentElement.clientHeight ]") == [ width, height ]
        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.05
      end
    end

    def wait_for_window_size(width, height)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + Capybara.default_max_wait_time

      loop do
        break if page.evaluate_script("[ window.outerWidth, window.outerHeight ]") == [ width, height ]
        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.05
      end
    end
end

# Waiting for importmap JavaScript (Turbo and Stimulus controllers) to finish
# booting after a full browser page load.
#
# `eagerLoadControllersFrom` loads each Stimulus controller asynchronously via
# dynamic `import()`. When a JS system spec runs first in a worker (cold cache),
# server-rendered HTML assertions pass before Turbo and Stimulus finish booting,
# causing immediate scripted clicks to bypass Turbo or run without connected
# controllers.
module SystemJsReadyHelper
  def visit(...)
    super
    wait_for_js_ready
  end

  def wait_for_js_ready
    return unless page.driver.is_a?(Capybara::Selenium::Driver)

    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + Capybara.default_max_wait_time

    loop do
      ready = page.evaluate_script(<<~JS)
        (() => {
          if (!document.querySelector('script[type="importmap"]')) return true
          if (document.documentElement.dataset.turboConfirmReady !== "true") return false
          if (!window.Stimulus) return false

          for (const el of document.querySelectorAll("[data-controller]")) {
            for (const id of el.getAttribute("data-controller").trim().split(/\\s+/)) {
              if (id && !window.Stimulus.getControllerForElementAndIdentifier(el, id)) return false
            }
          }
          return true
        })()
      JS
      return if ready
      return if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.05
    end
  rescue StandardError
    nil
  end
end

# Up from 2 seconds, because CI runs several browsers at once and they share the
# cores. A spec that passes doesn't wait any longer for it.
Capybara.default_max_wait_time = 5

RSpec.configure do |config|
  config.include SystemFrameHelper, type: :system
  config.include SystemPageFocusHelper, type: :system
  config.include SystemWindowHelper, type: :system
  config.include SystemJsReadyHelper, type: :system

  # JavaScript system specs render the real stylesheet. Without a Tailwind build
  # the page is unstyled and visibility assertions (status dots, hidden
  # regions, overflow containers) pass or fail for the wrong reasons.
  # Tailwind only emits the utilities it finds in views and JavaScript, so any
  # template change can invalidate the build; a v4 build takes well under a
  # second, so rebuild unconditionally when JavaScript specs will run.
  #
  # Under parallel_tests the caller builds it once beforehand. Processes that
  # rebuilt it here would overwrite the file while others serve it, and the
  # build's own SimpleCov run would wait for every other process to finish.
  config.before(:suite) do
    next if ENV.key?("PARALLEL_TEST_GROUPS")

    if RSpec.world.filtered_examples.values.flatten.any? { |ex| ex.metadata[:type] == :system && ex.metadata[:js] }
      system("bin/rails", "tailwindcss:build", exception: true)
    end
  end

  config.before(:each, type: :system) do
    driven_by :rack_test
  end

  config.before(:each, type: :system, js: true) do
    driven_by :selenium, using: :headless_chrome, screen_size: [ 1400, 1400 ]
    emulate_page_focus
    resize_window_to(1400, 1400)
  end

  config.after(:each, type: :system) do
    Capybara.reset_sessions!
  end
end
