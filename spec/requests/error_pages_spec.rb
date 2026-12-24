require "rails_helper"

# Visitors land on these static pages when a request fails outside the app.
RSpec.describe "Static error pages" do
  def page_for(name)
    Nokogiri::HTML(Rails.public_path.join(name).read)
  end

  %w[400.html 404.html 422.html 500.html].each do |name|
    describe name do
      it "says what happened in one heading and links back to the app" do
        doc = page_for(name)

        expect(doc.css("h1").size).to eq(1)
        expect(doc.at_css("h1").text.strip).not_to be_empty
        expect(doc.at_css("a[href='/']").text).to eq("Go to the start page")
      end

      it "leaves out advice meant for the site owner" do
        expect(page_for(name).text).not_to match(/logs|application owner/i)
      end
    end
  end

  it "tells a visitor on an old browser which browsers work" do
    text = page_for("406-unsupported-browser.html").at_css("main").text

    expect(text).to include("This browser is too old")
    expect(text).to include("Chrome, Edge, Firefox or Safari")
  end

  it "serves the not found page as a file" do
    get "/404.html"

    expect(response.body).to include("Page not found")
  end
end
