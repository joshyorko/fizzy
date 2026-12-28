class Mcp::ReviewItem < ApplicationRecord
  self.table_name = "mcp_review_items"

  belongs_to :review_subscription, class_name: "Mcp::ReviewSubscription"
  belongs_to :event
  belongs_to :card
  belongs_to :reviewed_by, class_name: "User", optional: true

  scope :pending, -> { where(superseded_at: nil, reviewed_at: nil) }
  scope :reviewed, -> { where.not(reviewed_at: nil) }
end
