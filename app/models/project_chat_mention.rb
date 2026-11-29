# NAKAMA のスレッド投稿でメンションされた会員。投稿した時点でそのプロジェクトの参加者だった人だけを記録する
# (Business::ProjectChats::SyncMentions)。本文中の記法 `[@表示名](customer:ID)` のうち、この記録がある相手だけを
# メンションとして表示し、表示名はその時点の名前に置き換える(名前の変更に追従するため)。
class ProjectChatMention < ApplicationRecord
  belongs_to :project_chat
  belongs_to :customer
end
