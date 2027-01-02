# Verifying that the browser actually delivered a click.
#
# This headless Chrome intermittently swallows the input Capybara synthesizes.
# JavaScript keeps running, frames keep arriving within milliseconds, and the
# target sits unobstructed at valid coordinates with hit testing resolving to
# it, yet no click event reaches the document and nothing responds: not from
# Capybara's click, not from Selenium's Actions API, not from a DevTools mouse
# dispatch at any coordinate, and a keystroke sent at the same moment is
# dropped too. Nothing raises, so the spec reads it as an app that ignored the
# click. It strikes an arbitrary click once any other example has run first,
# and a click dispatched from the page drives the app correctly at the very
# moment a native one is being swallowed, so the application is not what is
# stuck.
#
# So every click is checked, including the ones `check`, `uncheck` and `choose`
# make: a capture-phase listener on the document counts what arrives, and a
# click that produced nothing at all is dispatched again from the page. A real
# click always produces a click event, so this only fires where the alternative
# is a spurious failure. It also says so on stderr, because a click that
# silently does nothing can be a genuine regression, and that deserves to be
# visible rather than papered over.
#
# The native click still goes first, so everything it enforces still holds: the
# element has to be visible, in the viewport, enabled, and not covered by
# something else, or Selenium raises and the example fails as it should.
module CapybaraClickDelivery
  # Long enough for a click to make the round trip on a loaded machine, short
  # enough to pay repeatedly (a disabled control produces no click event by
  # design, and waits this out on every attempt).
  DELIVERY_WAIT = 1.0
  # The input types Capybara fills by sending key presses.
  TYPED_INPUTS = [ "", "text", "email", "password", "search", "tel", "url", "number" ].freeze

  def click(*keys, **options)
    return super unless verifiable_click?(keys, options)

    delivered = click_count
    super
    dispatch_click(text) unless click_reached_page?(delivered)
  end

  # Capybara ticks a box or picks a radio button by clicking it inside the
  # driver, which never goes through `click` above.
  def set(value, **options)
    if verifiable_text?(value, options)
      before = self.value.to_s
      result = super
      # A prefilled field that lost the text still holds its old value.
      set_from_page(value) unless reached? { |field| [ before, "" ].exclude?(field.value.to_s) || field.value == value }
      return result
    end
    return super unless verifiable_toggle?(value)

    delivered = click_count
    super
    dispatch_click(self[:id]) unless click_reached_page?(delivered)
    self
  end

  # Capybara picks an option with a native click inside the driver. A lost
  # one leaves a required select empty, and the browser then blocks the submit.
  def select_option(wait: nil)
    result = super
    select_from_page if verifiable_option? && !reached?(&:selected?)
    result
  end

  private

    # Sets a field's value from the page when no key press arrived. A lost
    # one leaves a required field empty, and the browser blocks the submit.
    def set_from_page(value)
      warn "[click-delivery] the browser did not deliver the text typed into " \
           "<#{tag_name}> #{self[:id].to_s.inspect}; setting it from the page"
      session.execute_script(<<~'JS', self, value)
        var field = arguments[0]
        var owner = field.tagName === "TEXTAREA" ? HTMLTextAreaElement : HTMLInputElement
        Object.getOwnPropertyDescriptor(owner.prototype, "value").set.call(field, arguments[1])
        field.dispatchEvent(new Event("input", { bubbles: true }))
        field.dispatchEvent(new Event("change", { bubbles: true }))
      JS
    end

    def select_from_page
      warn "[click-delivery] the browser did not deliver a click on " \
           "<option> #{text.to_s.strip.slice(0, 40).inspect}; selecting it from the page"
      session.execute_script(<<~'JS', self)
        var option = arguments[0]
        var select = option.closest("select")
        option.selected = true
        select.dispatchEvent(new Event("input", { bubbles: true }))
        select.dispatchEvent(new Event("change", { bubbles: true }))
      JS
    end

    # Only plain typed text is checked. A date or a file is set another way,
    # and an empty value has nothing to arrive.
    def verifiable_text?(value, options)
      value.is_a?(String) && !value.empty? && options.empty? &&
        driver.is_a?(Capybara::Selenium::Driver) &&
        (tag_name == "textarea" || (tag_name == "input" && TYPED_INPUTS.include?(self[:type].to_s)))
    end

    def verifiable_option?
      driver.is_a?(Capybara::Selenium::Driver) && tag_name == "option" && !disabled?
    end

    # Waits as long as a click is given for what the driver did to show.
    def reached?
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + DELIVERY_WAIT

      loop do
        return true if yield(self)
        return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.05
      end
    rescue StandardError
      # The page changed under the check, so the input plainly did something.
      true
    end

    def dispatch_click(label)
      warn "[click-delivery] the browser did not deliver a click on " \
           "<#{tag_name}> #{label.to_s.strip.slice(0, 40).inspect}; dispatching it from the page"
      session.execute_script("arguments[0].click()", self)
    end

    # Modifier keys and coordinate offsets have no page-dispatched equivalent,
    # and only the browser-backed driver has a page to dispatch from: rack_test
    # clicks the app directly and has nothing to swallow them.
    def verifiable_click?(keys, options)
      keys.empty? &&
        (options.keys - [ :wait ]).empty? &&
        driver.is_a?(Capybara::Selenium::Driver)
    end

    # A box already in the state asked for is never clicked, so it has no click
    # to wait for, and dispatching one would undo it.
    def verifiable_toggle?(value)
      driver.is_a?(Capybara::Selenium::Driver) &&
        tag_name == "input" &&
        %w[checkbox radio].include?(self[:type]) &&
        checked? != value
    end

    def click_count
      session.execute_script(<<~'JS')
        if (!window.__capybaraClickProbe) {
          window.__capybaraClickProbe = true
          window.__capybaraClicks = 0
          document.addEventListener("click", function () { window.__capybaraClicks += 1 }, true)
        }
      JS
      session.evaluate_script("window.__capybaraClicks") || 0
    rescue StandardError
      # Whatever state the page is in, it is not one this can reason about.
      nil
    end

    def click_reached_page?(delivered)
      return true if delivered.nil?

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + DELIVERY_WAIT

      loop do
        count = current_click_count
        # A counter that is gone means the document was replaced, and a dialog
        # or a navigation in flight means the click plainly did something.
        return true if count.nil? || count > delivered
        return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.05
      end
    end

    def current_click_count
      session.evaluate_script("window.__capybaraClicks")
    rescue StandardError
      nil
    end
end

Capybara::Node::Element.prepend(CapybaraClickDelivery)
