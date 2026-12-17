require 'standard_api/test_helper'

# A method of the model a request may include is declared with computed, and
# an association with association (Builder#computed, Builder#association)
class PolicyComputedTest < ActionDispatch::IntegrationTest
  include PolicyTestHelper

  def show_camera(include)
    get camera_path(create(:camera), format: 'json'), params: { include: include }, as: :json
    JSON.parse(response.body)
  end

  test 'computed declares methods a request may include' do
    with_camera_policy(proc { computed :specs, :history }) do
      json = show_camera([:specs, :history])

      assert_equal({ 'sensor' => 'CMOS', 'serial' => 'SN-123' }, json['specs'])
      assert_equal 'Symbol', json['history']['class']
    end
  end

  test "computed's if and unless hide it per record" do
    with_camera_policy(proc { computed :history, unless: -> { record&.hidden? } }) do
      assert show_camera([:history]).key?('history')

      get camera_path(create(:camera, hidden: true), format: 'json'), params: { include: [:history] }, as: :json
      assert_not JSON.parse(response.body).key?('history')
    end
  end

  test 'computed takes params, types, policy and policies, and not what only an association takes' do
    empty_policy_class { computed :owner, types: ['Account'], params: {} }
    empty_policy_class { computed :owner, policy: AccountPolicy }

    [{ orderable: true }, { filterable: true }, { writable: true }].each do |options|
      assert_raises(ArgumentError, options.inspect) { StandardAPI::Policy::Builder.new.computed(:owner, **options) }
    end
  end

  test 'computed takes schema with params, policy and types' do
    empty_policy_class { computed :owner, types: ['Account'], params: {}, schema: { type: 'object' } }
    empty_policy_class { computed :owner, policy: AccountPolicy, schema: :owner_schema }
    empty_policy_class { computed :owner, schema: -> { {} } }
  end

  test 'a schema that is not a Hash, Symbol or Proc raises when declared' do
    ['object', [{}], nil, 1].each do |schema|
      assert_raises(ArgumentError, schema.inspect) { empty_policy_class { computed :owner, schema: schema } }
      assert_raises(ArgumentError, schema.inspect) { StandardAPI::Policy::Builder.new.computed(:owner, schema: schema) }
    end
  end

  test 'a schema Symbol or Proc that does not give a Hash raises when described' do
    with_camera_policy(proc { computed :history, schema: -> { 'object' } }) do
      assert_raises(ArgumentError) { CamerasController.new.send(:model_policy, Camera).include_schema(:history) }
    end
  end

  test "an association can't take schema" do
    error = assert_raises(ArgumentError) { empty_policy_class { association :photo, schema: {} } }
    assert_match "association photo can't take schema:; it's described from its model", error.message
    assert_raises(ArgumentError) { empty_policy_class { associations :photo, :account, schema: {} } }
  end

  test 'a name is declared with association or computed, not both' do
    assert_raises(ArgumentError) { StandardAPI::Policy::Builder.new.association(:photo).computed(:photo) }
    assert_raises(ArgumentError) { StandardAPI::Policy::Builder.new.computed(:specs).association(:specs) }
  end

  test "an association that isn't one, or computed that's an association, raises when it's included" do
    with_camera_policy(proc { association :history }) do
      error = assert_raises(ArgumentError) { show_camera([:history]) }
      assert_match "history of Camera isn't an association; declare a method with computed", error.message
    end

    with_camera_policy(proc { remove :photo; computed :photo }) do
      error = assert_raises(ArgumentError) { show_camera([:photo]) }
      assert_match 'photo of Camera is an association, so is declared with association, not computed', error.message
    end
  end

  test 'computed can be declared in attributes_for' do
    with_camera_policy(proc { attributes_for(-> { :all }) { |_key| computed :history } }) do
      assert show_camera([:history]).key?('history')
    end
  end

end
