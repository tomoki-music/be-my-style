module MailDeliverySuppressions
  # 配送通知(RFC 3464 の multipart/report; report-type=delivery-status)を、構造化された項目だけで読む。
  # message/delivery-status のパートが無いメール(件名・本文だけのエラー通知、普通のメール)は nil を返す。
  # 件名・本文の文言では判断しない。
  class DsnParser
    Recipient = Struct.new(:final_recipient, :original_recipient, :action, :status, keyword_init: true)
    Report = Struct.new(:original_message_id, :recipients, :reported_at, keyword_init: true)

    ORIGINAL_HEADER_TYPES = %w[text/rfc822-headers message/rfc822 message/rfc822-headers].freeze

    def self.call(raw)
      new(raw).call
    end

    def initialize(raw)
      @raw = raw.to_s
    end

    def call
      mail = Mail.new(@raw)
      status_part = find_part(mail, "message/delivery-status")
      return nil if status_part.nil?

      per_message, *per_recipient = field_blocks(status_part.body.decoded)
      recipients = per_recipient.map { |fields| build_recipient(fields) }.compact
      return nil if recipients.empty?

      Report.new(
        original_message_id: original_message_id(mail),
        recipients: recipients,
        reported_at: parse_time(per_message&.fetch("arrival-date", nil)) || safe_date(mail)
      )
    rescue StandardError => e
      Rails.logger.warn("[MailDeliverySuppressions::DsnParser] 読み取れない配送通知 #{e.class}")
      nil
    end

    private

    def find_part(mail, mime_type)
      [mail, *mail.all_parts].find { |part| part.mime_type.to_s.downcase == mime_type }
    end

    # 「フィールド: 値」の塊を空行で区切って読む(継続行は前の値につなげる)。名前は小文字にする。
    def field_blocks(text)
      text.to_s.gsub("\r\n", "\n").split(/\n[ \t]*\n/).map do |block|
        fields = {}
        last = nil
        block.each_line do |line|
          if line.match?(/\A[ \t]/) && last
            fields[last] = "#{fields[last]} #{line.strip}"
          elsif (match = line.match(/\A([A-Za-z0-9-]+)[ \t]*:[ \t]*(.*)\z/m))
            last = match[1].downcase
            fields[last] = match[2].strip
          end
        end
        fields
      end.reject(&:empty?)
    end

    def build_recipient(fields)
      final = address_of(fields["final-recipient"])
      action = fields["action"].to_s.strip.downcase
      return nil if final.blank? || action.blank?

      Recipient.new(
        final_recipient: final,
        original_recipient: address_of(fields["original-recipient"]),
        action: action,
        status: fields["status"].to_s[/\A\s*([245]\.\d{1,3}\.\d{1,3})/, 1]
      )
    end

    # "rfc822; someone@example.com" → "someone@example.com"
    def address_of(value)
      return nil if value.blank?

      address = value.include?(";") ? value.split(";", 2).last : value
      address.to_s.strip.delete_prefix("<").delete_suffix(">").strip.presence
    end

    # 返送された元メールのヘッダーにある Message-ID(BeMyStyle の送信記録と照合する)。
    def original_message_id(mail)
      part = [mail, *mail.all_parts].find { |p| ORIGINAL_HEADER_TYPES.include?(p.mime_type.to_s.downcase) }
      return nil if part.nil?

      original = Mail.new(part.body.decoded)
      original.message_id.to_s.presence
    end

    def parse_time(value)
      return nil if value.blank?

      Time.zone.parse(value)
    rescue ArgumentError
      nil
    end

    def safe_date(mail)
      mail.date&.to_time&.in_time_zone
    rescue StandardError
      nil
    end
  end
end
