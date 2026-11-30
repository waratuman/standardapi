require 'standard_api/test_helper'

# A method rendered as an include is called with the params a request nests
# in its include under +params+, as its +params+ declares
# (Builder#association, Policy#include_params)
class PolicyIncludeParamsTest < ActionDispatch::IntegrationTest
  include PolicyTestHelper

  # What Camera#history was called with, rendering a camera with +include+
  # and CamerasController::Policy with +declarations+
  def history(declarations, include)
    with_camera_policy(declarations) do
      get camera_path(create(:camera), format: 'json'), params: { include: include }, as: :json
      JSON.parse(response.body)['history'] if response.ok?
    end
  end

  test 'a permit list passes the params it permits, as a Hash with Symbol keys' do
    json = history(proc { association :history, params: [:status, { range: [:gt, :lt] }, { ids: [] }] },
      history: { params: { status: 'inactive', range: { gt: '1' }, ids: ['1', '2'] } })

    assert_response :ok
    assert_equal({ 'status' => 'inactive', 'range' => { 'gt' => '1' }, 'ids' => ['1', '2'] }, json['filter'])
    assert_equal 'Hash', json['class']
    assert_equal ['Symbol'], json['keys']
  end

  test "a permit list rejects params it doesn't permit, naming them" do
    declarations = proc { association :history, params: [:status, { range: [:gt, :lt] }] }

    history(declarations, history: { params: { status: 'inactive', other: 'x' } })
    assert_response :bad_request
    assert_match 'history[params][other]', response.body

    history(declarations, history: { params: { range: { gt: '1', eq: '2' } } })
    assert_response :bad_request
    assert_match 'history[params][range][eq]', response.body
  end

  test '{} passes any params, as the ActionController::Parameters sent' do
    json = history(proc { association :history, params: {} }, history: { params: { status: 'inactive', other: { x: '1' } } })

    assert_response :ok
    assert_equal({ 'status' => 'inactive', 'other' => { 'x' => '1' } }, json['filter'])
    assert_equal 'ActionController::Parameters', json['class']
  end

  test 'a Proc or Symbol is run on the Policy, given the params, and passes what it returns' do
    declarations = proc do
      association :history, params: ->(params) { params.permit(:status).merge(by: current_requester) }
      define_method(:current_requester) { 'requester' }
    end
    json = history(declarations, history: { params: { status: 'inactive', other: 'x' } })

    assert_response :ok
    assert_equal({ 'status' => 'inactive', 'by' => 'requester' }, json['filter'])
    assert_equal ['Symbol'], json['keys']

    declarations = proc do
      association :history, params: :history_params
      define_method(:history_params) { |params| { status: params[:status].upcase } }
    end
    assert_equal({ 'status' => 'INACTIVE' }, history(declarations, history: { params: { status: 'inactive' } })['filter'])
  end

  test 'a Proc can reject the params' do
    declarations = proc do
      association :history, params: ->(params) { raise StandardAPI::UnpermittedParameters.new(['history[params][forbidden]']) if params.key?(:forbidden); params }
    end

    history(declarations, history: { params: { forbidden: 'x' } })
    assert_response :bad_request
    assert_match 'history[params][forbidden]', response.body
  end

  test 'a method is called without arguments when no params are sent' do
    declarations = proc { association :history, params: [:status] }

    [[:history], { history: true }, { history: { params: {} } }].each do |include|
      json = history(declarations, include)
      assert_response :ok
      assert_equal 'Symbol', json['class'], include.inspect
    end
  end

  test "params are rejected for a method that doesn't take them" do
    history(proc { association :history }, history: { params: { status: 'inactive' } })
    assert_response :bad_request
    assert_match 'history[params]', response.body
  end

  test "params that aren't an object are rejected" do
    history(proc { association :history, params: {} }, history: { params: 'inactive' })
    assert_response :bad_request
  end

  test "a params key that isn't in a method's include is rejected" do
    with_camera_policy(proc { association :history, params: {} }) do
      get camera_path(create(:camera), format: 'json'), params: { include: { params: { status: 'x' } } }, as: :json
      assert_response :bad_request
    end
  end

  test 'params are passed on index' do
    with_camera_policy(proc { association :history, params: [:status] }) do
      create(:camera)
      get cameras_path(format: 'json'), params: { limit: 100, include: { history: { params: { status: 'inactive' } } } }, as: :json

      assert_response :ok
      assert_equal [{ 'status' => 'inactive' }], JSON.parse(response.body).map { |camera| camera['history']['filter'] }.uniq
    end
  end

  test 'a method that returns records takes params alongside what is included of them' do
    with_camera_policy(proc { association :photos_by_format, types: [Photo], params: [:format] }) do
      png = create(:photo, format: 'png')
      create(:photo, format: 'jpg')

      get camera_path(create(:camera), format: 'json'), params: { include: { photos_by_format: { params: { format: 'png' }, account: true } } }, as: :json

      assert_response :ok
      photos = JSON.parse(response.body)['photos_by_format']
      assert_equal [png.id], photos.map { |photo| photo['id'] }
      assert photos.first.key?('account')
    end
  end

  test 'Policies a method can render with have to give it the same params' do
    status = empty_policy_class { association :history, params: [:status] }
    same = empty_policy_class { association :history, params: ->(params) { params.permit(:status) } }
    more = empty_policy_class { association :history, params: ->(params) { params.permit(:status).merge(by: 'x') } }
    controller = CamerasController.new
    controller.stubs(:params).returns(ActionController::Parameters.new)
    includes = { history: { params: { status: 'inactive' } } }

    sanitized = controller.send(:sanitize_includes, includes, Camera, [status, same])
    assert_equal({ 'status' => 'inactive' }, sanitized['history']['params'].to_h)

    # Each permits status, but they'd call it with different params
    assert_raises(StandardAPI::UnpermittedParameters) do
      controller.send(:sanitize_includes, includes, Camera, [status, more])
    end
  end

  test 'params: is only for a method' do
    policy = empty_policy_class { association :photo, params: [:status] }
    assert_raises(ArgumentError) do
      policy.new(CamerasController.new, Camera).include_params('photo', ActionController::Parameters.new(status: 'x'))
    end
  end

  test 'params: has to be a permit list, {}, a Symbol or a Proc' do
    [[:status], {}, :history_params, -> (params) { params }].each do |params|
      empty_policy_class { association :history, params: params }
    end

    ['status', { status: true }, 1].each do |params|
      assert_raises(ArgumentError, params.inspect) { empty_policy_class { association :history, params: params } }
      assert_raises(ArgumentError, params.inspect) { StandardAPI::Policy::Builder.new.association(:history, params: params) }
    end
  end

  test 'a Proc or Symbol params: makes the Policy vary by requester' do
    assert_not empty_policy_class { association :history, params: [:status] }.varies_by_requester?
    assert empty_policy_class { association :history, params: ->(params) { params } }.varies_by_requester?
  end

  test 'the query schema describes the params of a method' do
    with_camera_policy(proc { association :history, params: [:status] }) do
      get query_schema_cameras_path(format: 'json')
      schema = JSON.parse(response.body)
      include = schema.dig('$defs').values.find { |definition| definition.dig('properties', 'history') }
      history = include.dig('properties', 'history', 'anyOf').last

      assert_equal 'object', history.dig('properties', 'params', 'type')
    end

    # Without params:, it doesn't take them
    with_camera_policy(proc { association :history }) do
      get query_schema_cameras_path(format: 'json')
      include = JSON.parse(response.body).dig('$defs').values.find { |definition| definition.dig('properties', 'history') }
      assert_nil include.dig('properties', 'history', 'anyOf').last.dig('properties', 'params')
    end
  end

end
