require 'standard_api/test_helper'

class QuerySchemaTest < ActionDispatch::IntegrationTest

  def query_schema(path)
    get path
    assert_response :ok
    JSON(response.body)
  end

  def camera_schema
    @camera_schema ||= query_schema(query_schema_cameras_path(format: 'json'))
  end

  def schemer(schema)
    JSONSchemer.schema(schema)
  end

  def resolve(schema, ref)
    schema.dig(*ref['$ref'].delete_prefix('#/').split('/'))
  end

  test 'Controller#query_schema.json is a valid JSON Schema' do
    [camera_schema, query_schema(query_schema_properties_path(format: 'json'))].each do |schema|
      assert JSONSchemer.valid_schema?(schema), JSONSchemer.validate_schema(schema).map { |e| e['error'] }.join("\n")
    end
  end

  test 'Controller#query_schema.json limit and offset' do
    assert_equal({ 'type' => 'integer', 'minimum' => 0, 'maximum' => 1000 }, camera_schema.dig('properties', 'limit'))
    assert_equal [{ 'required' => ['limit'] }, { 'required' => ['select'] }], camera_schema['anyOf']
    assert_equal 'integer', camera_schema.dig('properties', 'offset', 'type')
    assert_not schemer(camera_schema).valid?({ 'where' => { 'id' => 1 } })

    schema = query_schema(query_schema_unlimited_index_path(format: 'json'))
    assert_nil schema.dig('properties', 'limit', 'maximum')
    assert_nil schema['anyOf']
  end

  test 'Controller#query_schema.json where only lists what the Policy makes filterable' do
    where = camera_schema.dig('$defs', 'CameraWhere', 'anyOf', 0, 'properties')

    assert_equal ['id', 'make', 'photo_id', 'photo'], where.keys
    # Only the operators the Policy lists
    assert_equal ['eq', 'in'], where.dig('photo_id', 'anyOf').last['properties'].keys
    # Any operator, narrowed to the ones for a string
    assert_includes where.dig('make', 'anyOf').last['properties'].keys, 'ilike'
    assert_not_includes where.dig('id', 'anyOf').last['properties'].keys, 'ilike'
    # An association refers to what the associated model's Policy makes filterable
    assert_equal({ '$ref' => '#/$defs/PhotoWhere' }, where.dig('photo', 'anyOf', 1))
    assert_equal ['id', 'account_id', 'properties'], camera_schema.dig('$defs', 'PhotoWhere', 'anyOf', 0, 'properties').keys
  end

  test 'Controller#query_schema.json without anything filterable has no where' do
    assert_nil query_schema(query_schema_references_path(format: 'json')).dig('properties', 'where')
  end

  test 'Controller#query_schema.json where reads an object as operators' do
    path = query_schema_cameras_path(format: 'json')

    # CamerasController::Policy makes make filterable with any operator, and photo_id with eq and in
    with_camera_policy(proc { attribute :make, :json; attribute :photo_id, :unknown }) do
      schema = query_schema(path)
      schemer = schemer(schema)
      assert JSONSchemer.valid_schema?(schema)

      [
        { 'make' => { 'eq' => { 'a' => 1 } } },
        { 'make' => { 'has_key' => 'a' } },
        { 'make' => true },
        { 'photo_id' => 1 },
        { 'photo_id' => 'a' },
        { 'photo_id' => { 'eq' => 1 } },
        { 'photo_id' => [1, 2] }
      ].each do |where|
        assert schemer.valid?({ 'where' => where, 'limit' => 1 }), where.inspect
      end

      [
        # An object isn't a value to compare with, but operators
        { 'make' => { 'a' => 1 } },
        { 'make' => { 'bogus' => 1 } },
        { 'photo_id' => { 'gt' => 1 } },
        { 'photo_id' => { 'bogus' => 1 } }
      ].each do |where|
        assert_not schemer.valid?({ 'where' => where, 'limit' => 1 }), where.inspect
      end
    end
  end

  test 'Controller#query_schema.json accepts the wheres the server accepts' do
    schemer = schemer(camera_schema)
    [
      { 'where' => { 'make' => 'Sony' } },
      { 'where' => { 'make' => { 'ilike' => 'so%' } } },
      { 'where' => { 'photo_id' => [1, 2] } },
      { 'where' => [{ 'make' => 'Sony' }, 'OR', { 'id' => 1 }] },
      { 'where' => { 'photo' => { 'account_id' => 1 } } },
      { 'where' => { 'photo' => true } }
    ].each do |query|
      assert schemer.valid?(query.merge('limit' => 1)), query.inspect

      get cameras_path(format: 'json'), params: query.merge(limit: 1)
      assert_response :ok, query.inspect
    end
  end

  test 'Controller#query_schema.json rejects the wheres the server rejects' do
    schemer = schemer(camera_schema)
    [
      { 'where' => { 'hidden' => true } },
      { 'where' => { 'photo_id' => { 'gt' => 1 } } },
      { 'where' => { 'photo' => { 'format' => 'jpg' } } },
      { 'where' => [{ 'make' => 'Sony' }, 'OR', { 'hidden' => true }] }
    ].each do |query|
      assert_not schemer.valid?(query.merge('limit' => 1)), query.inspect

      get cameras_path(format: 'json'), params: query.merge(limit: 1)
      assert_response :bad_request, query.inspect
    end
  end

  test 'Controller#query_schema.json order' do
    schema = query_schema(query_schema_account_path(format: 'json'))
    schemer = schemer(schema)

    names = schema.dig('properties', 'order', 'anyOf', 0, 'enum')
    assert_includes names, 'id'
    assert_includes names, 'property.id'

    # The object is built once, into $defs
    object = { '$ref' => '#/$defs/OrderObject' }
    assert_equal object, schema.dig('properties', 'order', 'anyOf', 1)
    assert_equal object, schema.dig('properties', 'order', 'anyOf', 2, 'items', 'anyOf', 1)
    assert_equal 'object', schema.dig('$defs', 'OrderObject', 'type')

    assert schemer.valid?({ 'order' => 'id', 'limit' => 1 })
    assert schemer.valid?({ 'order' => { 'id' => 'desc' }, 'limit' => 1 })
    assert schemer.valid?({ 'order' => { 'id' => { 'desc' => 'nulls_last' } }, 'limit' => 1 })
    assert schemer.valid?({ 'order' => [{ 'property' => { 'name' => 'asc' } }, 'id'], 'limit' => 1 })
    assert_not schemer.valid?({ 'order' => 'name', 'limit' => 1 })
    assert_not schemer.valid?({ 'order' => { 'id' => 'sideways' }, 'limit' => 1 })
  end

  test 'Controller#query_schema.json order under an empty Hash permit accepts nothing' do
    camera_schema
    defs = StandardAPI::Helpers::JSONSchema::Defs.new
    controller.helpers.send(:json_schema_order, [:id, { photos: [] }], Camera, defs, 'Order')

    assert_equal({ 'not' => {} }, defs.dig('OrderObject', 'properties', 'photos'))
  end

  test 'Controller#query_schema.json include' do
    schemer = schemer(camera_schema)

    # The object is built once, into $defs
    object = { '$ref' => '#/$defs/Include' }
    assert_equal object, camera_schema.dig('properties', 'include', 'anyOf', 0)
    assert_equal object, camera_schema.dig('properties', 'include', 'anyOf', 2, 'items', 'anyOf', 1)
    assert_equal 'object', camera_schema.dig('$defs', 'Include', 'type')

    assert schemer.valid?({ 'include' => 'photo', 'limit' => 1 })
    assert schemer.valid?({ 'include' => { 'photo' => { 'account' => true } }, 'limit' => 1 })
    assert schemer.valid?({ 'include' => { 'photo' => { 'where' => { 'id' => 1 }, 'limit' => 2 } }, 'limit' => 1 })
    assert schemer.valid?({ 'include' => ['photo', 'specs'], 'limit' => 1 })
    assert_not schemer.valid?({ 'include' => 'camera', 'limit' => 1 })
    assert_not schemer.valid?({ 'include' => { 'photo' => { 'properties' => true } }, 'limit' => 1 })
    # Not checked by the Policy, but used
    assert schemer.valid?({ 'include' => { 'photo' => { 'distinct_on' => 'id' } }, 'limit' => 1 })
    assert_not schemer.valid?({ 'include' => { 'photo' => { 'offset' => 1 } }, 'limit' => 1 })
  end

  test 'Controller#query_schema.json an include whose name is taken by another is added to it' do
    camera_schema
    defs = StandardAPI::Helpers::JSONSchema::Defs.new
    ref = { '$ref' => '#/$defs/CameraPhotoInclude' }

    photo = controller.helpers.send(:json_schema_include, { 'account' => {} }, Photo, defs, name: 'CameraPhotoInclude')
    assert_equal ref, photo.dig('anyOf', 0)
    properties = defs.dig('CameraPhotoInclude', 'properties').dup

    # The same include again changes nothing
    controller.helpers.send(:json_schema_include, { 'account' => {} }, Photo, defs, name: 'CameraPhotoInclude')
    assert_equal properties, defs.dig('CameraPhotoInclude', 'properties')

    # Another include adds what it permits, and what both have is unchanged
    other = controller.helpers.send(:json_schema_include, { 'photo' => {} }, Camera, defs, name: 'CameraPhotoInclude')
    assert_equal ref, other.dig('anyOf', 0)
    assert_equal properties.keys + ['photo'], defs.dig('CameraPhotoInclude', 'properties').keys
    assert_equal properties, defs.dig('CameraPhotoInclude', 'properties').except('photo')
  end

  test "Controller#query_schema.json describes an association's includes from its policy" do
    through = Class.new(StandardAPI::Policy) { associations :property }
    policy = Class.new(PropertyPolicy) { association :landlord, policy: through }
    policies = ApplicationController.standard_api_policies.merge('property' => policy)
    ApplicationController.stubs(:standard_api_policies).returns(policies)
    query = query_schema(query_schema_properties_path(format: 'json'))

    landlord = query.dig('$defs', 'Include', 'properties', 'landlord', 'anyOf', 1, 'allOf', 0, 'anyOf', 0)
    assert_equal ['property'], (resolve(query, landlord)['properties'].keys - StandardAPI::Controller::RESERVED_INCLUDE_KEYS)
    assert schemer(query).valid?({ 'include' => { 'landlord' => { 'property' => true } }, 'limit' => 1 })
    assert_not schemer(query).valid?({ 'include' => { 'landlord' => { 'photos' => true } }, 'limit' => 1 })
  ensure
    ApplicationController.unstub(:standard_api_policies)
  end

  test "Controller#query_schema.json describes a polymorphic association's includes from its types" do
    query = query_schema(query_schema_references_path(format: 'json'))
    schemer = schemer(query)

    # ReferencePolicy declares subject with types: ['Property']
    [
      { 'subject' => { 'landlord' => true } },
      { 'subject' => { 'landlord' => { 'photos' => true }, 'limit' => 1 } },
      { 'subject' => 'landlord' }
    ].each do |include|
      assert schemer.valid?({ 'include' => include, 'limit' => 1 }), include.inspect

      get references_path(format: 'json'), params: { include: include, limit: 1 }
      assert_response :ok, include.inspect
    end

    [
      { 'subject' => { 'document_attachments' => true } },
      { 'subject' => { 'where' => { 'id' => 1 } } }
    ].each do |include|
      assert_not schemer.valid?({ 'include' => include, 'limit' => 1 }), include.inspect

      get references_path(format: 'json'), params: { include: include, limit: 1 }
      assert_response :bad_request, include.inspect
    end
  end

  test 'Controller#query_schema.json an include with nothing to include of its own takes a when' do
    schema = query_schema(query_schema_properties_path(format: 'json'))
    schemer = schemer(schema)
    property = create(:property)

    # PropertyPolicy declares english_name, a method, by name
    assert_equal({ '$ref' => '#/$defs/PropertyWhen' },
      schema.dig('$defs', 'Include', 'properties', 'english_name', 'anyOf', 1, 'properties', 'when'))

    [
      { 'english_name' => true },
      { 'english_name' => { 'when' => { 'id' => property.id } } }
    ].each do |include|
      assert schemer.valid?({ 'include' => include, 'limit' => 1 }), include.inspect

      get properties_path(format: 'json'), params: { include: include, limit: 1 }
      assert_response :ok, include.inspect
    end

    # PropertyPolicy doesn't make name filterable
    include = { 'english_name' => { 'when' => { 'name' => 'a' } } }
    assert_not schemer.valid?({ 'include' => include, 'limit' => 1 })
    get properties_path(format: 'json'), params: { include: include, limit: 1 }
    assert_response :bad_request

    # Nothing else is presented, as it has no records of its own to limit or
    # filter
    assert_not schemer.valid?({ 'include' => { 'english_name' => { 'limit' => 1 } }, 'limit' => 1 })
    assert_not schemer.valid?({ 'include' => { 'english_name' => { 'where' => { 'id' => 1 } } }, 'limit' => 1 })
  end

  test "Controller#query_schema.json include order is checked against what the included model's Policy makes orderable" do
    schema = camera_schema
    schemer = schemer(schema)

    # PhotoPolicy makes id, created_at and account_id orderable
    assert_equal ['id', 'created_at', 'account_id'], schema.dig('$defs', 'PhotoOrder', 'anyOf', 0, 'enum')
    assert_equal({ '$ref' => '#/$defs/PhotoOrderObject' }, schema.dig('$defs', 'PhotoOrder', 'anyOf', 1))
    assert schemer.valid?({ 'include' => { 'photo' => { 'order' => { 'id' => 'desc' } } }, 'limit' => 1 })
    assert_not schemer.valid?({ 'include' => { 'photo' => { 'order' => { 'format' => 'asc' } } }, 'limit' => 1 })

    get cameras_path(format: 'json'), params: { include: { photo: { order: { format: 'asc' } } }, limit: 1 }
    assert_response :bad_request
  end

  test 'Controller#query_schema.json group_by lists the filterable columns and join no associations' do
    schema = camera_schema
    schemer = schemer(schema)

    # The columns CamerasController::Policy makes filterable, not the photo association
    assert_equal({ 'type' => 'string', 'enum' => ['id', 'make', 'photo_id'] }, schema.dig('properties', 'group_by', 'anyOf', 0))
    assert_equal 'string', schema.dig('properties', 'join', 'type')
    assert_no_match(/hidden|retired|"photo"/, schema['properties'].slice('group_by', 'join').to_json)

    assert schemer.valid?({ 'select' => { 'count' => '*' }, 'group_by' => ['make', 'photo_id'] })
    assert schemer.valid?({ 'select' => { 'count' => '*' }, 'group_by' => 'make' })
    assert_not schemer.valid?({ 'select' => { 'count' => '*' }, 'group_by' => ['make', 'hidden'] })
    assert_not schemer.valid?({ 'select' => { 'count' => '*' }, 'group_by' => 1 })
    assert_not schemer.valid?({ 'join' => ['photo'], 'limit' => 1 })

    # Without a filterable column there is nothing to group by
    with_camera_policy(-> { attributes :id, :make, :photo_id, filterable: false }) do
      assert_nil query_schema(query_schema_cameras_path(format: 'json')).dig('properties', 'group_by')
    end

    # The server still only groups by a column of the model
    get calculate_cameras_path(format: 'json'), params: { select: { count: '*' }, group_by: 'cameras.make' }
    assert_response :bad_request
  end

  test 'Controller#query_schema.json params the Policy does not check' do
    properties = camera_schema['properties']

    %w(distinct_on join).each do |name|
      assert_match 'Not checked by the Policy.', properties.dig(name, 'description'), name
    end
    %w(group_by select).each do |name|
      assert_no_match 'Not checked by the Policy.', properties.dig(name, 'description'), name
    end
  end

  test 'Controller#query_schema.json include when lists the attributes the Policy makes filterable with eq' do
    schema = camera_schema

    # CamerasController::Policy makes id and make filterable with any operator, and photo_id with eq
    assert_equal ['id', 'make', 'photo_id'], schema.dig('$defs', 'CameraWhen', 'properties').keys
    assert_equal false, schema.dig('$defs', 'CameraWhen', 'additionalProperties')

    schemer = schemer(schema)
    assert schemer.valid?({ 'include' => { 'photo' => { 'when' => { 'make' => 'Canon' } } }, 'limit' => 1 })
    assert_not schemer.valid?({ 'include' => { 'photo' => { 'when' => { 'hidden' => false } } }, 'limit' => 1 })

    get cameras_path(format: 'json'), params: { include: { photo: { when: { hidden: false } } }, limit: 1 }
    assert_response :bad_request
  end

  test 'Controller#query_schema.json accepts the unchecked params the server accepts' do
    create(:camera, photo: create(:photo))
    schemer = schemer(camera_schema)
    queries = [
      [cameras_path(format: 'json'), { 'join' => 'photo', 'limit' => 1 }],
      [cameras_path(format: 'json'), { 'include' => { 'photo' => { 'when' => { 'make' => 'Canon' } } }, 'limit' => 1 }],
      [calculate_cameras_path(format: 'json'), { 'select' => { 'count' => '*' } }],
      [calculate_cameras_path(format: 'json'), { 'select' => [{ 'maximum' => 'id' }, { 'count' => { 'distinct' => 'make' } }] }],
      [calculate_cameras_path(format: 'json'), { 'select' => { 'count' => '*' }, 'group_by' => 'make' }]
    ]
    queries << [cameras_path(format: 'json'), { 'distinct_on' => 'make', 'limit' => 1 }] if postgres?

    queries.each do |path, query|
      assert schemer.valid?(query), query.inspect

      get path, params: query
      assert_response :ok, query.inspect
    end

    assert_not schemer.valid?({ 'select' => { 'median' => 'id' } })
  end

  test 'Controller#query_schema_for is public and gives what query_schema.json renders' do
    assert_equal camera_schema, controller.query_schema_for(Camera).as_json
  end

  test 'Controller#query_schema_for with ref leaves other models to the caller' do
    camera_schema
    refs = []
    schema = controller.query_schema_for(Camera, ref: ->(model, kind) {
      refs << [model, kind]
      { '$ref' => "test://#{model.model_name.plural}##{kind}" } if model == Photo
    }).as_json

    # Only Camera's own are built: what its params use, and its where, order
    # and include for the schemas of other models to refer to
    assert_equal ['CameraWhere', 'CameraWhen', 'Include', 'CameraOrder', 'CameraInclude'].sort, schema['$defs'].keys.sort
    assert_equal({ '$ref' => 'test://photos#Where' }, resolve(schema, schema.dig('properties', 'where')).dig('anyOf', 0, 'properties', 'photo', 'anyOf', 1))
    assert_includes refs, [Photo, 'Include']
    assert_not_includes refs.map(&:first), Camera

    # Returning nil builds it, as without ref
    built = controller.query_schema_for(Camera, ref: ->(*) { nil }).as_json
    assert_equal camera_schema.except('$defs'), built.except('$defs')
    assert_equal camera_schema['$defs'], built['$defs'].slice(*camera_schema['$defs'].keys)
  end

  test 'Controller#query_schema_for with ref has what the schemas of other models refer to' do
    camera_schema
    refs = []
    ref = ->(model, kind) {
      refs << [model, kind]
      { '$ref' => "test://#{model.model_name.plural}#/$defs/#{model.name}#{kind}" }
    }
    controller.query_schema_for(Camera, ref: ref)
    assert_not_empty refs

    # Each is in the $defs of the schema it points to
    refs.uniq.each do |model, kind|
      schema = controller.query_schema_for(model, ref: ref).as_json
      assert_includes schema['$defs'].keys, "#{model.name}#{kind}"
    end

    # The include is the one of an association, with its options, not the
    # top level's
    schema = controller.query_schema_for(Photo, ref: ref).as_json
    assert_includes schema.dig('$defs', 'PhotoInclude', 'properties').keys, 'limit'
    assert_not_includes schema.dig('$defs', 'Include', 'properties').keys, 'limit'
  end

  test 'Controller#query_schema_for can be called from the ref of another' do
    camera_schema
    ref = ->(model, kind) { { '$ref' => "test://#{model.model_name.plural}##{kind}" } }
    expected = controller.query_schema_for(Camera, ref: ref).as_json

    built = []
    schema = controller.query_schema_for(Camera, ref: ->(model, kind) {
      built << controller.query_schema_for(model).as_json
      ref.call(model, kind)
    }).as_json

    assert_not_empty built
    assert_equal expected, schema
  end

end
