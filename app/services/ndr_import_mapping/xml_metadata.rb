class NdrImportMapping
  # An XML file's metadata: its root element with the records left out, so a header (or a trailer)
  # can be read with the same column mappings as a record. Streamed from a file, so only the
  # metadata is ever in memory, however many records the file has.
  module XmlMetadata
    # +record+ says whether a child of the root, by its name, is a record (or holds the records).
    def self.from_file(path, record)
      path = SafeFile.safepath_to_string(path) if path.is_a?(SafePath)
      File.open(path) do |io|
        root = nil
        Nokogiri::XML::Reader(io, nil, nil, Nokogiri::XML::ParseOptions::NONET).each do |node|
          next unless node.node_type == Nokogiri::XML::Reader::TYPE_ELEMENT

          if node.depth.zero? then root = empty_root(node)
          elsif node.depth == 1 && !record.call(node.local_name) then root.add_child(node.outer_xml)
          end
        end
        root
      end
    end

    # The root element's namespace URI, read from the start of the file.
    def self.namespace(path)
      path = SafeFile.safepath_to_string(path) if path.is_a?(SafePath)
      File.open(path) do |io|
        Nokogiri::XML::Reader(io, nil, nil, Nokogiri::XML::ParseOptions::NONET).
          find { _1.node_type == Nokogiri::XML::Reader::TYPE_ELEMENT }&.namespace_uri
      end
    end

    # The same, from a document already parsed (the prototyper's preview).
    def self.from_root(root, record)
      root.dup.tap { |copy| copy.element_children.each { _1.remove if record.call(_1.name) } }
    end

    # The root element's own tag, namespaces and attributes included, with nothing inside it.
    def self.empty_root(node)
      attributes = node.namespaces.merge(node.attribute_hash).map do |name, value|
        " #{name}=#{value.encode(xml: :attr)}"
      end
      Nokogiri::XML("<#{node.name}#{attributes.join}/>", nil, nil, Nokogiri::XML::ParseOptions::NONET).root
    end
  end
end
