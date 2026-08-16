module MappingsHelper
  # ndr_import maps dates/times to Date/DateTime/Time objects; render them
  # as plain dates rather than full ISO timestamps.
  def format_cell(value)
    return value.strftime("%Y-%m-%d") if value.respond_to?(:strftime)

    value.to_s
  end
end
