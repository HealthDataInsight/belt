require "ndr_support/safe_file"
require "ndr_import/file/registry"

SafePath.configure!(Rails.root.join("config/filesystem_paths.yml"))
