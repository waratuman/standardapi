require 'standard_api/test_helper'

class ReadSchemaTest < ActionDispatch::IntegrationTest
  include PolicyTestHelper

  def read_schema(path, **params)
    get path, params: params
    assert_response :ok
    JSON(response.body)
  end

  test 'Controller#read_schema.json lists every column' do
    schema = read_schema(read_schema_properties_path(format: 'json'))

    assert_equal 'https://json-schema.org/draft/2020-12/schema', schema['$schema']
    assert_equal Property.column_names + ['errors'], schema['properties'].keys
    assert_equal Property.column_names, schema['required']
    assert_equal false, schema['additionalProperties']
  end

  test 'Controller#read_schema.json types, as rendered' do
    properties = read_schema(read_schema_properties_path(format: 'json'))['properties']

    assert_equal 'integer', properties.dig('id', 'type')
    assert_equal ['string', 'null'], properties.dig('name', 'type')
    # BigDecimal renders as a String
    assert_equal ['string', 'null'], properties.dig('size', 'type')
    assert_equal 'date-time', properties.dig('created_at', 'format')
  end

  test 'Controller#read_schema.json enum' do
    properties = read_schema(read_schema_documents_path(format: 'json'))['properties']

    assert_equal 'string', properties.dig('level', 'type')
    assert_equal ['public', 'secret'], properties.dig('level', 'enum')
  end

  test 'Controller#read_schema.json binary' do
    properties = read_schema(read_schema_references_path(format: 'json'))['properties']

    assert_equal 'base16', properties.dig('sha', 'contentEncoding')
    # A custom type is rendered however it casts
    assert_equal({}, properties['custom_binary'])
  end

  test 'Controller#read_schema.json a json column is any JSON value' do
    assert_equal({}, controller_helpers.json_schema_for_type('json'))
    assert_equal({}, controller_helpers.json_schema_for_type('jsonb'))
    assert_equal({ type: 'object' }, controller_helpers.json_schema_for_type('hstore'))

    with_camera_policy(proc { attribute :make, :json }) do
      make = read_schema(read_schema_cameras_path(format: 'json')).dig('properties', 'make')
      assert_not make.key?('type')

      schemer = JSONSchemer.schema(make)
      [{ 'a' => 1 }, [1, 2], 'a', 1, nil].each { |value| assert schemer.valid?(value), value.inspect }
    end
  end

  def controller_helpers
    ApplicationController.new.helpers
  end

  test 'Controller#read_schema.json with excludes requires nothing' do
    schema = read_schema(read_schema_cameras_path(format: 'json'))

    # Left out rather than empty
    assert_not schema.key?('required')
    # The Policy hides make from hidden cameras only
    assert_includes schema['properties'].keys, 'make'
  end

  test 'Controller#read_schema.json is served at schema/read.json' do
    get '/properties/schema/read.json'
    assert_response :ok
    assert_equal 'Property', JSON(response.body)['title']
  end

  test 'Controller#read_schema.json leaves out what a Policy hides from the model' do
    # record is nil for the model, so this hides email from the schema
    policy_class = Class.new(AccountPolicy) { attribute :email, if: -> { record&.persisted? } }

    with_model_policy(Account, policy_class) do
      schema = read_schema(read_schema_account_path(format: 'json'))
      assert_not_includes schema['properties'].keys, 'email'
      assert_includes schema['properties'].keys, 'name'
      # A condition varies by record, so nothing is required
      assert_not schema.key?('required')
    end
  end

  test 'Controller#read_schema_for is public and gives what read_schema.json renders' do
    schema = read_schema(read_schema_properties_path(format: 'json'), include: 'landlord')

    assert_equal schema, controller.read_schema_for(Property, controller.send(:includes)).as_json
  end

  test 'Controller#read_schema.json include has_many' do
    schema = with_model_policy(Property, Class.new(PropertyPolicy) { associations :accounts }) do
      read_schema(read_schema_properties_path(format: 'json'), include: 'accounts')
    end

    assert_equal 'array', schema.dig('properties', 'accounts', 'type')
    assert_equal ['string', 'null'], schema.dig('properties', 'accounts', 'items', 'properties', 'email', 'type')
    assert_includes schema['required'], 'accounts'
  end

  test 'Controller#read_schema.json declares the 2020-12 dialect at its root only' do
    schema = read_schema(read_schema_properties_path(format: 'json'), include: 'landlord')

    assert_equal 'https://json-schema.org/draft/2020-12/schema', schema['$schema']
    assert_not schema.dig('properties', 'landlord').key?('$schema')
  end

  test 'Controller#read_schema.json an include with a when is not required' do
    path = read_schema_properties_path(format: 'json')
    matching = create(:property, name: 'a')
    other = create(:property, name: 'b')
    include = { landlord: { when: { name: 'a' } } }

    with_model_policy(Property, Class.new(PropertyPolicy) { attribute :name, filterable: true }) do
      assert_includes read_schema(path, include: 'landlord')['required'], 'landlord'

      schema = read_schema(path, include: include)
      assert_not_includes schema['required'], 'landlord'
      assert_includes schema['properties'].keys, 'landlord'

      # #index only renders it for the records that match
      get properties_path(format: 'json'), params: { include: include, limit: 10 }
      records = JSON(response.body)
      assert_equal [true, false], [matching, other].map { |p| records.find { |r| r['id'] == p.id }.key?('landlord') }
      records.each { |record| assert JSONSchemer.schema(schema).valid?(record), record.inspect }
    end
  end

  test 'Controller#read_schema.json include has_one' do
    schema = read_schema(read_schema_properties_path(format: 'json'), include: 'landlord')

    assert_equal ['object', 'null'], schema.dig('properties', 'landlord', 'type')
    assert_equal Account.column_names + ['errors'], schema.dig('properties', 'landlord', 'properties').keys
  end

  test 'Controller#read_schema.json an included association is nullable unless its presence is validated' do
    # Camera's belongs_to :photo is optional
    schema = read_schema(read_schema_cameras_path(format: 'json'), include: 'photo')
    assert_equal ['object', 'null'], schema.dig('properties', 'photo', 'type')

    # A required belongs_to (optional: false, or belongs_to_required_by_default)
    # validates its presence
    Camera.stubs(:validators_on).returns([])
    Camera.stubs(:validators_on).with(:photo).returns([ActiveRecord::Validations::PresenceValidator.new(attributes: [:photo])])
    schema = read_schema(read_schema_cameras_path(format: 'json'), include: 'photo')
    assert_equal 'object', schema.dig('properties', 'photo', 'type')
  end

  test 'Controller#read_schema.json include of a method' do
    schema = read_schema(read_schema_properties_path(format: 'json'), include: 'english_name')

    assert_equal({}, schema.dig('properties', 'english_name'))
  end

  def camera_read_schema(declarations, include: 'history')
    with_camera_policy(declarations) { return read_schema(read_schema_cameras_path(format: 'json'), include: include) }
  end

  test 'Controller#read_schema.json include of a method with a Hash schema' do
    declarations = proc { computed :history, schema: { type: 'object', properties: { class: { type: ['string', 'null'] } } } }
    expected = { 'type' => 'object', 'properties' => { 'class' => { 'type' => ['string', 'null'] } } }

    assert_equal expected, camera_read_schema(declarations).dig('properties', 'history')
    assert_not camera_read_schema(declarations, include: nil)['properties'].key?('history')
  end

  test 'Controller#read_schema.json include of a method with a Symbol or Proc schema' do
    symbol = proc do
      computed :history, schema: :history_schema
      define_method(:history_schema) { { type: 'array' } }
    end
    proc_schema = proc do
      computed :history, schema: -> { { type: current_requester } }
      define_method(:current_requester) { 'string' }
    end

    assert_equal({ 'type' => 'array' }, camera_read_schema(symbol).dig('properties', 'history'))
    assert_equal({ 'type' => 'string' }, camera_read_schema(proc_schema).dig('properties', 'history'))
  end

  test 'Controller#read_schema.json include of a method with a schema and a condition' do
    declarations = proc { computed :history, schema: { type: 'object' }, unless: -> { record&.hidden? } }

    assert_equal({ 'type' => 'object' }, camera_read_schema(declarations).dig('properties', 'history'))
  end

  test 'Controller#query_schema.json is the same for a method with a schema' do
    plain = nil
    with_camera_policy(proc { computed :history }) { plain = read_schema(query_schema_cameras_path(format: 'json')) }
    with_camera_policy(proc { computed :history, schema: { type: 'object' } }) do
      assert_equal plain, read_schema(query_schema_cameras_path(format: 'json'))
    end
  end

  test 'Controller#read_schema.json include not permitted' do
    get read_schema_properties_path(format: 'json'), params: { include: 'not_declared' }

    assert_response :bad_request
  end

  test 'Controller#read_schema.json with a custom partial' do
    schema = read_schema(read_schema_photos_path(format: 'json'))

    assert_equal 'object', schema['type']
    assert_equal 'Rendered by photos/photo', schema['description']
    assert_nil schema['properties']
  end

  test 'Controller#read_schema.json describes attributes without a column' do
    schema = read_schema(read_schema_documents_path(format: 'json'))

    assert_equal ['integer', 'null'], schema.dig('properties', 'page_count', 'type')
    # A partial select may leave it out
    assert_not_includes schema['required'], 'page_count'
    assert_includes schema['required'], 'level'
  end

  test 'Controller#show.json with an attribute without a column validates against Controller#read_schema.json' do
    document = create(:document)
    schemer = JSONSchemer.schema(read_schema(read_schema_documents_path(format: 'json')))

    get document_path(document, format: 'json')
    assert_response :ok
    assert_equal 1, JSON(response.body)['page_count']
    assert_empty schemer.validate(JSON(response.body)).map { |e| e['error'] }
  end

  test "Controller#read_schema.json description from the Policy's comment" do
    schema = read_schema(read_schema_cameras_path(format: 'json'))

    assert_equal 'The manufacturer', schema.dig('properties', 'make', 'description')
  end

  test 'Controller#read_schema.json describes an attribute a Policy adds' do
    with_model_policy(Account, Class.new(AccountPolicy) { attribute :nickname, :string }) do
      schema = read_schema(read_schema_account_path(format: 'json'))

      # null defaults to true, and without a column it isn't required
      assert_equal({ 'type' => ['string', 'null'] }, schema.dig('properties', 'nickname'))
      assert_not_includes schema['required'], 'nickname'
      assert_equal Account.column_names + ['nickname', 'errors'], schema['properties'].keys
    end
  end

  test "Controller#read_schema.json leaves out what the Policy doesn't declare" do
    with_model_policy(Property, Class.new(StandardAPI::Policy) { attributes :id, :name }) do
      schema = read_schema(read_schema_properties_path(format: 'json'))

      assert_equal ['id', 'name', 'errors'], schema['properties'].keys
      assert_equal ['id', 'name'], schema['required']
    end
  end

  test "Controller#read_schema.json describes included models from their Policy" do
    with_model_policy(Account, Class.new(AccountPolicy) { attribute :nickname, :string }) do
      schema = read_schema(read_schema_properties_path(format: 'json'), include: 'landlord')

      assert_equal ['string', 'null'], schema.dig('properties', 'landlord', 'properties', 'nickname', 'type')
    end
  end

  test 'Controller#read_schema.json is a valid JSON Schema' do
    schema = with_model_policy(Property, Class.new(PropertyPolicy) { associations :accounts }) do
      read_schema(read_schema_properties_path(format: 'json'), include: { accounts: true, landlord: true })
    end

    assert JSONSchemer.valid_schema?(schema), JSONSchemer.validate_schema(schema).map { |e| e['error'] }.join("\n")
  end

  test 'Controller#show.json validates against Controller#read_schema.json' do
    property = create(:property, accounts: [create(:account)], landlord: create(:account))
    includes = { accounts: true, landlord: true }

    with_model_policy(Property, Class.new(PropertyPolicy) { associations :accounts }) do
      schemer = JSONSchemer.schema(read_schema(read_schema_properties_path(format: 'json'), include: includes))

      get property_path(property, format: 'json'), params: { include: includes }
      assert_response :ok

      assert_empty schemer.validate(JSON(response.body)).map { |e| e['error'] }
    end
  end

  test 'records of each resource validate against their read_schema.json' do
    property = create(:property, photos: [create(:photo)])
    pages = {
      property_path(property, format: 'json', include: { photos: true, landlord: true }) => read_schema_properties_path(format: 'json', include: { photos: true, landlord: true }),
      photo_path(property.photos.first, format: 'json') => read_schema_photos_path(format: 'json'),
      document_path(create(:document), format: 'json') => read_schema_documents_path(format: 'json'),
      reference_path(create(:reference), format: 'json') => read_schema_references_path(format: 'json'),
      camera_path(create(:camera), format: 'json') => read_schema_cameras_path(format: 'json')
    }

    # json_schemer only decodes base64 itself
    encodings = { 'base16' => ->(value) { value.match?(/\A(\h\h)*\z/) ? [true, [value].pack('H*')] : [false, nil] } }

    pages.each do |record_path, schema_path|
      get schema_path
      assert_response :ok
      schema = JSONSchemer.schema(JSON(response.body), content_encodings: encodings)
      get record_path
      assert_response :ok

      errors = schema.validate(JSON(response.body)).map { |e| "#{e['data_pointer']}: #{e['type']}" }
      assert_empty errors, "#{record_path} doesn't validate against #{schema_path}"
    end
  end

  test 'Controller#index.json records validate against Controller#read_schema.json' do
    create(:property)
    create(:property).update_columns(name: nil, description: nil, size: nil, active: nil)
    schemer = JSONSchemer.schema(read_schema(read_schema_properties_path(format: 'json')))

    get properties_path(format: 'json'), params: { limit: 10 }
    assert_response :ok

    JSON(response.body).each do |record|
      assert_empty schemer.validate(record).map { |e| e['error'] }
    end
  end

end
