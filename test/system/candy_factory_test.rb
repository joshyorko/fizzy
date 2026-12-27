require "application_system_test_case"

class CandyFactoryTest < ApplicationSystemTestCase
  test "only existing Golden Tickets get wrappers, and leaving restores the board" do
    sign_in_as(users(:david))
    board = boards(:writebook)
    Current.with(account: board.account, user: users(:david)) do
      board.cards.create!(title: "Caramel", creator: users(:david), status: :published).gild
      board.cards.create!(title: "Nougat", creator: users(:david), status: :published)
    end

    visit board_url(board)
    assert_selector "h1 fizzy-factory:defined:not([active])", visible: :all
    assert_no_selector "fizzy-factory button"

    find("body").send_keys([ :alt, :shift, "w" ])
    assert_selector "fizzy-factory[active] button"
    assert_selector ".card-columns .card.golden-effect", text: "Caramel" do |ticket|
      ticket.evaluate_script("getComputedStyle(this, '::before').backgroundImage.includes('candy-wrapper')")
    end
    assert_selector ".card-columns .card:not(.golden-effect)", text: "Nougat"

    find("fizzy-factory button").click
    assert_no_selector "fizzy-factory[active]", visible: :all
    assert_selector ".card-columns .card.golden-effect", text: "Caramel" do |ticket|
      ticket.evaluate_script("!getComputedStyle(this, '::before').backgroundImage.includes('candy-wrapper')")
    end
  end
end
