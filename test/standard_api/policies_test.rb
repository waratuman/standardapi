require 'standard_api/test_helper'

class PoliciesTest < ActionDispatch::IntegrationTest

  KEYS = %i(name type enum default primary_key null array comment
    auto_populated read_only required validations autoinclude)

  def policies(model, controller: PropertiesController.new)
    controller.record_policy(model).attributes
  end

  def attribute(model, name, **options)
    policies(model, **options).find { |a| a[:name] == name }
  end

  # Have Property's Policy declare +names+ too
  def declare_on_property(*names)
    declared = Property.attribute_names + names
    policy = Class.new(StandardAPI::Policy) { attributes(*declared) }
    ApplicationController.stubs(:standard_api_policies).returns('property' => policy)
  end

  test 'one definition per attribute, in attribute order, with every key' do
    definitions = policies(Property)

    assert_equal Property.attribute_names, definitions.map { |a| a[:name] }
    definitions.each { |a| assert_equal KEYS, a.keys }
  end

  test 'types, defaults and column facts' do
    id = attribute(Property, 'id')
    assert_equal 'integer', id[:type]
    assert_equal true, id[:primary_key]
    assert_equal false, id[:null]

    created_at = attribute(Property, 'created_at')
    assert_equal 'datetime', created_at[:type]
    assert_equal false, created_at[:primary_key]

    assert_equal 2, attribute(Property, 'numericality')[:default]
    assert_equal false, attribute(Property, 'active')[:default]
    assert_nil attribute(Property, 'description')[:default]
  end

  test 'enums are strings, named by their default' do
    level = attribute(Document, 'level', controller: DocumentsController.new)
    assert_equal 'string', level[:type]
    assert_equal ['public', 'secret'], level[:enum]
    assert_equal 'public', level[:default]

    rating = attribute(Document, 'rating', controller: DocumentsController.new)
    assert_nil rating[:default]
    assert_nil attribute(Document, 'type', controller: DocumentsController.new)[:enum]
  end

  test 'comment is the column comment' do
    skip "Adapter does not support column comments" if !postgres? && !mariadb?

    assert_equal 'Ratings are 1-10, where 10 is great',
      attribute(Document, 'rating', controller: DocumentsController.new)[:comment]
  end

  test 'read_only follows writable' do
    assert_equal false, attribute(Property, 'name')[:read_only]
    assert_equal true, attribute(Property, 'created_at')[:read_only]
    assert_equal true, attribute(Property, 'id')[:read_only]
  end

  test 'read_only is true unless the Policy makes an attribute writable, and it is not attr_readonly' do
    # ReferencePolicy makes nothing writable
    assert_equal true, attribute(Reference, 'key', controller: ReferencesController.new)[:read_only]

    with_model_policy(Reference, Class.new(ReferencePolicy) { attribute :key, writable: true }) do
      assert_equal false, attribute(Reference, 'key', controller: ReferencesController.new)[:read_only]

      Reference.stubs(:readonly_attribute?).returns(false)
      Reference.stubs(:readonly_attribute?).with('key').returns(true)
      assert_equal true, attribute(Reference, 'key', controller: ReferencesController.new)[:read_only]
    end
  end

  test 'an STI subclass uses the Policy of its base class' do
    controller = DocumentsController.new

    # DocumentPolicy makes file and type writable
    assert_equal controller.record_policy(Document).writable_attributes, controller.record_policy(Pdf).writable_attributes
    assert_equal false, attribute(Pdf, 'type', controller: controller)[:read_only]
    assert_equal true, attribute(Pdf, 'rating', controller: controller)[:read_only]

    # and so does creating or updating one
    params = ActionController::Parameters.new(type: 'Pdf', rating: 3)
    assert_equal({ 'type' => 'Pdf' }, controller.send(:filter_model_params, Pdf.new, params).to_h)

    policy = Class.new(StandardAPI::Policy) { attribute :type, comment: 'From the Policy of Document' }
    DocumentsController.stubs(:standard_api_policies).returns('document' => policy)
    assert_equal 'From the Policy of Document', attribute(Pdf, 'type', controller: DocumentsController.new)[:comment]
  end

  test 'a NOT NULL writable attr_readonly attribute is read only and required' do
    Reference.stubs(:readonly_attribute?).returns(false)
    Reference.stubs(:readonly_attribute?).with('key').returns(true)
    # Columns are frozen, so stub a NOT NULL copy of key's
    key_column = Reference.columns_hash['key'].dup
    key_column.stubs(:null).returns(false)
    columns = Reference.columns_hash.merge('key' => key_column)
    Reference.stubs(:columns_hash).returns(columns)

    # It can be set on create, but never changed
    with_model_policy(Reference, Class.new(ReferencePolicy) { attribute :key, writable: true }) do
      key = attribute(Reference, 'key', controller: ReferencesController.new)
      assert_equal true, key[:read_only]
      assert_equal true, key[:required]
    end
  end

  test 'an attr_readonly attribute is read only even when the Policy makes it writable' do
    # CamerasController::Policy makes make writable, which is NOT NULL and
    # validated for presence
    Camera.stubs(:readonly_attribute?).returns(false)
    Camera.stubs(:readonly_attribute?).with('make').returns(true)

    make = attribute(Camera, 'make', controller: CamerasController.new)
    assert_equal true, make[:read_only]
    assert_equal true, make[:required]
  end

  test 'required' do
    # presence validation
    assert_equal true, attribute(Property, 'name')[:required]
    # acceptance validation, which allows nil unless told otherwise
    assert_equal false, attribute(Property, 'agree_to_terms')[:required]
    # NOT NULL but not writable through the Policy
    assert_equal false, attribute(Property, 'created_at')[:required]
    # nullable without validations
    assert_equal false, attribute(Property, 'description')[:required]
    # NOT NULL and writable
    assert_equal true, attribute(Camera, 'make', controller: CamerasController.new)[:required]
  end

  test 'validations' do
    assert_equal [{ kind: :presence, options: {} }], attribute(Property, 'name')[:validations]
    assert_equal [
      { kind: :format, options: { with: /\d{3}-\d{3}-\d{4}/ } },
      { kind: :length, options: { minimum: 9, maximum: 12, allow_blank: true } }
    ], attribute(Property, 'phone_number')[:validations]
    assert_equal [], attribute(Property, 'description')[:validations]
  end

  test 'definitions are built once per model' do
    controller = PropertiesController.new
    assert_same policies(Property, controller: controller).first,
      policies(Property, controller: controller).first
  end

  test "a Policy's declarations change the definitions" do
    # CamerasController::Policy sets a comment on make
    assert_equal 'The manufacturer', attribute(Camera, 'make', controller: CamerasController.new)[:comment]
    assert_nil attribute(Camera, 'hidden', controller: CamerasController.new)[:comment]
  end

  test 'type is the ActiveModel type' do
    assert_equal 'decimal', attribute(Property, 'size')[:type]
    assert_equal 'text', attribute(Property, 'description')[:type]
    assert_equal 'boolean', attribute(Property, 'active')[:type]
    assert_equal 'binary', attribute(Reference, 'sha', controller: ReferencesController.new)[:type]
    # an `attribute` declaration over a binary column
    assert_equal 'lsn', attribute(Reference, 'custom_binary', controller: ReferencesController.new)[:type]
  end

  test 'array columns are typed by their elements' do
    skip "Adapter does not support array columns" if !postgres?

    aliases = attribute(Property, 'aliases')
    assert_equal 'string', aliases[:type]
    assert_equal true, aliases[:array]
  end

  test 'date, time and datetime stay apart' do
    model = Class.new(Property) do
      def self.name = 'Property'
      attribute :opened_on, :date
      attribute :opens_at, :time
      attribute :inspected_at, :datetime
    end
    declare_on_property('opened_on', 'opens_at', 'inspected_at')

    assert_equal %w(date time datetime), %w(opened_on opens_at inspected_at).map { |name|
      attribute(model, name)[:type]
    }
  end

  test 'given a record, one definition per attribute its query selected' do
    create(:property)
    controller = PropertiesController.new

    record = Property.select(:id, :name).first
    assert_equal %w(id name), controller.record_policy(record).attributes.map { |a| a[:name] }
    assert_equal attribute(Property, 'name'), controller.record_policy(record).attributes.last
  end

  test 'an attribute only a query selects is used once declared with a type' do
    create(:property)
    record = Property.select('properties.*, 1 AS rank').first

    assert_not_includes PropertiesController.new.record_policy(record).attributes.map { |a| a[:name] }, 'rank'

    names = Property.attribute_names
    policy = Class.new(StandardAPI::Policy) do
      attributes(*names)
      attribute :rank, :integer
    end
    ApplicationController.stubs(:standard_api_policies).returns('property' => policy)

    rank = PropertiesController.new.record_policy(record).attributes.last
    assert_equal 'rank', rank[:name]
    assert_equal 'integer', rank[:type]
  end

  test 'records with the same attributes share definitions' do
    create(:property)
    create(:property)
    controller = PropertiesController.new
    first, second = Property.limit(2).to_a

    assert_same controller.record_policy(first).attributes, controller.record_policy(second).attributes
    assert_same controller.record_policy(Property).attributes, controller.record_policy(first).attributes
  end

  test "records are rendered from their Policy's definitions" do
    camera = create(:camera)
    Camera.any_instance.stubs(:thumbnail_url).returns('/thumb.png')

    with_camera_policy(proc { remove :retired; attribute :thumbnail_url, :string }) do
      get camera_path(camera, format: 'json')
      assert_response :ok
      body = JSON(response.body)
      assert_equal '/thumb.png', body['thumbnail_url']
      assert_not body.key?('retired')
      assert_equal camera.make, body['make']
    end
  end

  test 'a Policy can vary definitions by record' do
    sony = create(:camera, make: 'Sony')
    leica = create(:camera, make: 'Leica')
    controller = CamerasController.new
    declarations = proc do
      attributes_for(-> { record&.make }) { |make| attribute :make, comment: make }
    end

    with_camera_policy(declarations) do
      assert_nil attribute(Camera, 'make', controller: controller)[:comment]
      make = ->(record) { controller.record_policy(record).attributes.find { |s| s[:name] == 'make' } }
      assert_equal 'Sony', make.(sony)[:comment]
      assert_equal 'Leica', make.(leica)[:comment]
      # and once per record
      assert_same controller.record_policy(sony).attributes, controller.record_policy(sony).attributes
    end
  end

  test "records are rendered from each record's definitions" do
    create(:camera, retired: false)
    create(:camera, retired: true)

    with_camera_policy(proc { attribute :make, unless: -> { record&.retired? } }) do
      get cameras_path(format: 'json'), params: { limit: 10 }
      assert_response :ok
      retired, active = JSON(response.body).partition { |c| c['retired'] }
      assert_not retired.first.key?('make')
      assert active.first.key?('make')
    end
  end

  test 'an attribute without a column' do
    model = Class.new(Property) do
      def self.name = 'Property'
      attribute :nickname, :string
    end
    declare_on_property('nickname')

    definitions = policies(model)
    assert_equal 'nickname', definitions.last[:name]
    assert_equal({
      name: 'nickname', type: 'string', enum: nil, default: nil,
      primary_key: false, null: nil, array: false, comment: nil,
      auto_populated: nil, read_only: true, required: false, validations: [], autoinclude: true
    }, definitions.last)
  end

end
