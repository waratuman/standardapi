require 'standard_api/test_helper'

# writable: { if:, unless: } permits an attribute or association only when its
# conditions pass, for the record being written or nil for a model
class PolicyWritableConditionsTest < ActionDispatch::IntegrationTest
  include PolicyTestHelper

  def writable(policy, record = nil)
    policy.new(CamerasController.new, Camera).writable_attributes(record).keys
  end

  test 'writable if: and unless: permit it only when they pass' do
    admin = false
    policy = empty_policy_class do
      attribute :make, writable: true
      attribute :hidden, writable: { if: :admin? }
      attribute :retired, writable: { unless: -> { admin } }
      writable :password, if: -> { admin }

      define_method(:admin?) { admin }
    end

    assert_equal %w[make retired], writable(policy)
    admin = true
    assert_equal %w[make hidden password], writable(policy)
  end

  test 'writable conditions are run for the record being written, nil for a model' do
    policy = empty_policy_class do
      attribute :make, writable: { unless: -> { record&.retired? } }
    end

    assert_equal %w[make], writable(policy)
    assert_equal %w[make], writable(policy, Camera.new)
    assert_equal %w[make], writable(policy, create(:camera))
    assert_equal [], writable(policy, create(:camera, retired: true))
  end

  test 'writable conditions apply with on:' do
    policy = empty_policy_class do
      attribute :make, writable: { on: :update, if: -> { record.make == 'Leica' } }
    end

    assert_equal [], writable(policy)
    assert_equal [], writable(policy, create(:camera, make: 'Canon'))
    assert_equal %w[make], writable(policy, create(:camera, make: 'Leica'))
  end

  test 'writable conditions are a Symbol or a Proc' do
    error = assert_raises(ArgumentError) { empty_policy_class { attribute :make, writable: { if: true } } }
    assert_equal 'the writable if of make must be a Symbol or a Proc', error.message

    assert_raises(ArgumentError) { empty_policy_class { writable :password, unless: 'admin?' } }
  end

  test 'an attribute if: hides what renders, not what is writable' do
    policy = empty_policy_class { attribute :make, writable: true, if: -> { false } }
    assert_equal %w[make], writable(policy)
  end

  test 'a writable association with if: or unless: is written only when they pass' do
    admin = false
    policy = empty_policy_class do
      association :photos, writable: { if: -> { admin } }
      association :accounts, writable: { unless: -> { admin } }
    end
    policy_for = -> { policy.new(PropertiesController.new, Property) }

    assert_equal %w[accounts], policy_for.call.permitted_associations(nil)
    admin = true
    assert_equal %w[photos], policy_for.call.permitted_associations(nil)
  end

  test 'a create drops what a failing writable condition leaves unpermitted' do
    admin = false
    declarations = proc { attribute :retired, writable: { if: -> { admin } } }
    params = ActionController::Parameters.new(make: 'Leica', retired: true)
    filtered = -> { CamerasController.new.send(:filter_model_params, Camera.new, params).to_h }

    with_camera_policy(declarations) do
      assert_equal({ 'make' => 'Leica' }, filtered.call)
      admin = true
      assert_equal({ 'make' => 'Leica', 'retired' => true }, filtered.call)
    end
  end

  test "schema/write.json leaves out what's writable only when a condition passes" do
    admin = false
    declarations = proc { attribute :retired, writable: { if: -> { admin } } }
    properties = lambda do
      get write_schema_cameras_path(format: 'json')
      JSON(response.body).dig('properties', 'camera', 'properties').keys
    end

    with_camera_policy(declarations) do
      assert_not_includes properties.call, 'retired'
      admin = true
      assert_includes properties.call, 'retired'
    end
  end

  test "a model's definition is read only and not required while a writable condition fails" do
    admin = false
    policy = policy_class { attribute :make, writable: { if: -> { admin } } }

    assert_equal [true, false], definition(policy, 'make').values_at(:read_only, :required)
    admin = true
    assert_equal [false, true], definition(policy, 'make').values_at(:read_only, :required)
  end
end
