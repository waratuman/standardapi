require 'standard_api/test_helper'

# An attribute renders whether it's asked for or not, and an association or
# computed method only when the include param asks for it; autoinclude
# changes that
class PolicyAutoincludeTest < ActionDispatch::IntegrationTest
  include PolicyTestHelper

  def show(path, include = nil)
    get path, params: { include: include }.compact, as: :json
    assert_response :ok
    JSON.parse(response.body)
  end

  test 'an attribute declared autoinclude: false renders only when the include param asks for it' do
    with_camera_policy(proc { attribute :make, autoinclude: false }) do
      camera = create(:camera, make: 'Leica')

      assert_not show(camera_path(camera, format: 'json')).key?('make')
      assert_equal 'Leica', show(camera_path(camera, format: 'json'), [:make])['make']
      assert_equal ['Leica'], show(cameras_path(format: 'json', limit: 10), [:make]).map { |json| json['make'] }.uniq
      assert_not show(cameras_path(format: 'json', limit: 10)).first.key?('make')
    end
  end

  test "what's nested under an attribute is left out, and it's still included" do
    with_camera_policy(proc { attribute :make, autoinclude: false }) do
      json = show(camera_path(create(:camera, make: 'Leica'), format: 'json'), { make: { foo: true, where: { x: 1 } } })
      assert_equal 'Leica', json['make']
    end
  end

  test 'an attribute that renders anyway can be named in the include param, and one not declared cannot' do
    with_camera_policy(proc {}) do
      camera = create(:camera, make: 'Leica')
      assert_equal 'Leica', show(camera_path(camera, format: 'json'), [:make])['make']
      assert_equal 'Leica', show(camera_path(camera, format: 'json'), { make: { foo: true } })['make']

      # So making one autoinclude: true doesn't reject clients that ask for it
      get camera_path(camera, format: 'json'), params: { include: [:serial_last4] }, as: :json
      assert_response :bad_request
    end
  end

  test "an attribute that renders anyway isn't kept in the sanitized includes" do
    controller = CamerasController.new
    controller.stubs(:params).returns(ActionController::Parameters.new)
    controller.stubs(:request).returns(ActionDispatch::TestRequest.create)

    with_camera_policy(proc { attribute :hidden, autoinclude: false }) do
      assert_equal({ 'hidden' => {} }, controller.send(:sanitize_includes, { make: true, hidden: true }, Camera).to_h)
    end
  end

  test 'an association declared autoinclude: true renders when the include param does not ask for it' do
    photo = create(:photo)
    camera = create(:camera, photo: photo)

    with_camera_policy(proc { association :photo, autoinclude: true }) do
      assert_equal photo.id, show(camera_path(camera, format: 'json'))['photo']['id']
      assert_equal [photo.id], show(cameras_path(format: 'json', limit: 10)).map { |json| json.dig('photo', 'id') }.compact
    end

    with_camera_policy(proc {}) do
      assert_not show(camera_path(camera, format: 'json')).key?('photo')
    end
  end

  test 'a computed method declared autoinclude: true renders when the include param does not ask for it' do
    with_camera_policy(proc { computed :specs, autoinclude: true }) do
      assert_equal({ 'sensor' => 'CMOS', 'serial' => 'SN-123' }, show(camera_path(create(:camera), format: 'json'))['specs'])
    end
  end

  test 'what an included record autoincludes renders too, and Policies autoincluding each other end' do
    account = create(:account)
    photo = create(:photo, account: account)

    with_model_policy(Photo, Class.new(PhotoPolicy) { association :account, autoinclude: true }) do
      with_model_policy(Account, Class.new(AccountPolicy) { association :photos, autoinclude: true }) do
        json = show(photo_path(photo, format: 'json'))

        assert_equal account.id, json['account']['id']
        assert_equal [photo.id], json['account']['photos'].map { |included| included['id'] }
        # The photos of the account aren't autoincluded again
        assert_not json['account']['photos'].first.key?('account')
      end
    end
  end

  test 'autoinclude has to be true or false' do
    ['true', nil, 1].each do |autoinclude|
      assert_raises(ArgumentError, autoinclude.inspect) { empty_policy_class { attribute :make, autoinclude: autoinclude } }
      assert_raises(ArgumentError, autoinclude.inspect) { empty_policy_class { association :photo, autoinclude: autoinclude } }
      assert_raises(ArgumentError, autoinclude.inspect) { empty_policy_class { computed :specs, autoinclude: autoinclude } }
    end
  end

  test 'a definition says whether it renders without being asked for' do
    with_camera_policy(proc { attribute :make, autoinclude: false }) do
      definitions = CamerasController.new.record_policy(Camera).attributes.index_by { |definition| definition[:name] }
      assert_equal false, definitions['make'][:autoinclude]
      assert_equal true, definitions['id'][:autoinclude]
    end
  end

  test 'the read schema describes what renders, and the query schema what can be asked for' do
    with_camera_policy(proc { attribute :make, autoinclude: false; association :photo, autoinclude: true }) do
      read = show(read_schema_cameras_path(format: 'json'))
      assert_not read['properties'].key?('make')
      assert read['properties'].key?('photo')

      read = show(read_schema_cameras_path(format: 'json'), [:make])
      assert read['properties'].key?('make')

      query = show(query_schema_cameras_path(format: 'json'))
      include = query['$defs'].values.find { |definition| definition.dig('properties', 'make') }
      assert_equal({ 'anyOf' => [{ 'enum' => [true, 'true'] }, { 'type' => 'object' }] }, include['properties']['make'])
    end
  end

end
