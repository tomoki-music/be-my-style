# NAKAMA のスレッド投稿へのリアクション。1人が1投稿に付けられるのは1種類だけ((project_chat_id, customer_id) の一意制約)。
class ProjectChatReaction < ApplicationRecord
  # 表示順もこの順。キーは保存値、値は表示する絵文字と読み上げ用の名前。
  TYPES = {
    "thumbs_up" => { emoji: "👍", label: "いいね" },
    "heart" => { emoji: "❤️", label: "ハート" },
    "smile" => { emoji: "😄", label: "笑顔" },
    "tada" => { emoji: "🎉", label: "お祝い" },
    "eyes" => { emoji: "👀", label: "見ました" }
  }.freeze

  belongs_to :project_chat
  belongs_to :customer

  validates :reaction_type, inclusion: { in: TYPES.keys }
  validates :customer_id, uniqueness: { scope: :project_chat_id }
end
