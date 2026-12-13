module StandardAPI
  module TestCase
    module UpdateTests
      extend ActiveSupport::Testing::Declarative

      test '#update.json' do
        m = create_model

        attrs = attributes_for(singular_name).select{ |k,v| !model.readonly_attributes.include?(k.to_s) }
        create_webmocks(attrs)

        file_upload = attrs.any? { |k, v| v.is_a?(Rack::Test::UploadedFile) }
        as = file_upload ? nil : :json
        format = as ? nil : :json

        # The Policy decides what's writable for the record as it is before
        # the update
        was = m.class.find(m.id)

        drop_unpermitted { put resource_path(:update, :id => m.id, format: format), params: { singular_name => attrs }, as: as }
        assert_response :ok, "Updating #{m.class.name} with #{attrs.inspect}"

        # Only what the Policy makes writable on update, and doesn't assign,
        # is written from the params
        update_attributes(m.reload, was).select { |x| attrs.keys.map(&:to_s).include?(x) }.each do |key, value|
          message = "Model / Attribute: #{m.class.name}##{key}"
          if value.is_a?(BigDecimal)
            assert_equal_or_nil normalize_attribute(m, key, attrs[key.to_sym]).to_s.to_f, value.to_s.to_f, message
          else
            assert_equal_or_nil normalize_attribute(m, key, attrs[key.to_sym]), value, message
          end
        end
        assert JSON.parse(@response.body).is_a?(Hash)
      end

      test '#update.html redirects to #show.html' do
        m = create_model

        # This is just to instance @controller
        get resource_path(:show, id: m.id), as: :json

        return if @controller.method(:update).owner != StandardAPI

        attrs = attributes_for(singular_name).select{|k,v| !model.readonly_attributes.include?(k.to_s) }
        create_webmocks(attrs)

        drop_unpermitted { put resource_path(:update, :id => m.id), params: { singular_name => attrs } }

        assert_redirected_to m
      end

      test '#update.json with nested attributes' do
        m = create_model
        attrs = attributes_for(singular_name, :nested).select{|k,v| !model.readonly_attributes.include?(k.to_s) }
        mask.each { |k, v| attrs[k] = v }
        create_webmocks(attrs)

        file_upload = attrs.any? { |k, v| v.is_a?(Rack::Test::UploadedFile) }
        as = file_upload ? nil : :json
        format = as ? nil : :json

        was = m.class.find(m.id)

        drop_unpermitted { put resource_path(:update, id: m.id, format: format), params: { singular_name => attrs }, as: as }
        assert_response :ok, "Updating #{m.class.name} with #{attrs.inspect}"

        # (m.attribute_names & attrs.keys.map(&:to_s)).each do |test_key|
        update_attributes(m.reload, was).select { |x| attrs.keys.map(&:to_s).include?(x) }.each do |key, value|
          message = "Model / Attribute: #{m.class.name}##{key}"
          assert_equal_or_nil normalize_attribute(m, key, attrs[key.to_sym]), normalize_attribute(m, key, value), message
        end
        assert JSON.parse(@response.body).is_a?(Hash)
      end

      test '#update.json with invalid attributes' do
        trait = FactoryBot.factories[singular_name].definition.defined_traits.any? { |x| x.name.to_s == 'invalid' }

        if !trait
          skip("No invalid trait for #{model.name}. Skipping invalid tests")
          return
        end

        m = create_model
        attrs = attributes_for(singular_name, :invalid).select{|k,v| !model.readonly_attributes.include?(k.to_s) }
        create_webmocks(attrs)

        drop_unpermitted { put resource_path(:update, :id => m.id), params: { singular_name => attrs }, as: :json }
        assert_response :bad_request, "Updating #{m.class.name} with invalid attributes #{attrs.inspect}"
        assert JSON.parse(@response.body)['errors']
      end

      test '#update.json params[:include]' do
        travel_to Time.now do
          m = create_model
          attrs = attributes_for(singular_name, :nested).select{|k,v| !model.readonly_attributes.include?(k) }
          create_webmocks(attrs)

          file_upload = attrs.any? { |k, v| v.is_a?(Rack::Test::UploadedFile) }
          as = file_upload ? nil : :json
          format = as ? nil : :json

          drop_unpermitted { put resource_path(:update, :id => m.id, format: format), params: { include: includes, singular_name => attrs }, as: as }
          assert_response :ok, "Updating #{m.class.name} with #{attrs.inspect}"

          controller_model = @controller.instance_variable_get("@#{singular_name}")
          json = JSON.parse(response.body)
          includes.each do |included|
            assert json.key?(included.to_s), "#{included.inspect} not included in response"

            association = controller_model.class.reflect_on_association(included)
            next if !association

            if ['belongs_to', 'has_one'].include?(association.macro.to_s)
              view_attributes(controller_model.send(included)) do |key, value|
                message = "Model / Attribute: #{controller_model.send(included).class.name}##{key}"
                assert_equal json[included.to_s][key.to_s], value, message
              end
            else
              m = controller_model.send(included).first.try(:reload)
              m_json = if m && m.has_attribute?(:id)
                json[included.to_s].find { |x| x['id'] == normalize_to_json(m, :id, m.id) }
              elsif m
                json[included.to_s].find { |x| x.keys.all? { |key| x[key] == normalize_to_json(m, key, m[key]) } }
              else
                nil
              end

              view_attributes(m).each do |key, value|
                message = "Model / Attribute: #{m.class.name}##{key}"
                if m_json[key.to_s].nil?
                  assert_nil normalize_to_json(m, key, value), message
                else
                  assert_equal m_json[key.to_s], normalize_to_json(m, key, value), message
                end
              end

            end
          end
        end
      end

      test '#update.json mask_for' do
        m = create_model

        # This is just to instance @controller
        get resource_path(:index, format: :json), params: { limit: 1 }

        # If #mask_for isn't defined by StandardAPI we don't know how to
        # test other's implementation of #mask_for. Return and don't test.
        return if @controller.method(:mask_for).owner != StandardAPI

        @controller.define_singleton_method(:mask_for) do |table_name|
          { id: m.id + 1 }
        end
        assert_raises(::ActiveRecord::RecordNotFound) do
          drop_unpermitted { put resource_path(:update, :id => m.id), as: :json }
        end
      end

    end
  end
end
