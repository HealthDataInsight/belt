# Base class for Active Record models (the app has none of its own yet).
class ApplicationRecord < ActiveRecord::Base
  primary_abstract_class
end
