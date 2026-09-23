# Base controller: renders every page with the HDI-branded design system.
class ApplicationController < ActionController::Base
  include DesignSystem::Branded

  helper HdiHelper

  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  def brand
    'hdi'
  end
end
