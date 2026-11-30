require 'standard_api/test_helper'

# A writable json column takes an object or null, as schema/write.json
# describes it, holding any JSON value nested to any depth. One that holds an
# array or a scalar declares a permit.
class PolicyWritableJSONTest < ActionDispatch::IntegrationTest
  include PolicyTestHelper

  OBJECTS = {
    'an object' => { 'a' => 1, 'b' => 'two' },
    # Rails' deep munge drops a null from an array in the params, before
    # StandardAPI sees them
    'a nested structure' => { 'a' => [{ 'b' => [[1, 2], [{ 'c' => nil }]] }], 'd' => { 'e' => { 'f' => false } } },
    'an empty object' => {},
    'null' => nil
  }.freeze

  NOT_OBJECTS = {
    'an array of scalars' => [1, 'two', 3.5, true],
    'an array of objects' => [{ 'a' => 1 }, { 'b' => [2, 3] }],
    'an empty array' => [],
    'a string' => 'x',
    'a number' => 1,
    'a boolean' => false
  }.freeze

  # The names Policy#writable_attributes says take a json column's object
  def writable_json(policy, record = nil)
    policy.new(CamerasController.new, Camera).writable_attributes(record).filter_map { |name, takes| name if takes[:kind] == :json }
  end

  test 'a json column writable on that action, without a permit, takes an object or null' do
    policy = empty_policy_class do
      attributes :make, :metadata, writable: true
    end
    assert_equal %w[metadata], writable_json(policy)

    assert_equal [], writable_json(empty_policy_class { attribute :metadata })
    assert_equal [], writable_json(empty_policy_class { attribute :metadata, writable: { permit: {} } })
    assert_equal [], writable_json(empty_policy_class { attribute :metadata, writable: [:a] })

    policy = empty_policy_class { attribute :metadata, writable: { on: :update } }
    assert_equal [], writable_json(policy)
    assert_equal %w[metadata], writable_json(policy, create(:camera))
  end

  OBJECTS.each do |description, value|
    test "POST create and PATCH update save #{description} to a writable json column as sent" do
      with_camera_policy(proc { attribute :metadata, writable: true }) do
        post cameras_path(format: 'json'), params: { camera: { make: 'Leica', metadata: value } }, as: :json
        assert_response :created
        camera = Camera.last
        assert_equal value, camera.reload.metadata

        camera.update!(metadata: { 'before' => true })
        patch camera_path(camera, format: 'json'), params: { camera: { metadata: value } }, as: :json
        assert_response :ok
        assert_equal value, camera.reload.metadata
      end
    end
  end

  NOT_OBJECTS.each do |description, value|
    test "POST create and PATCH update don't save #{description} to a writable json column" do
      with_camera_policy(proc { attribute :metadata, writable: true }) do
        post cameras_path(format: 'json'), params: { camera: { make: 'Leica', metadata: value } }, as: :json
        assert_response :created
        camera = Camera.last
        assert_nil camera.reload.metadata

        camera.update!(metadata: { 'before' => true })
        patch camera_path(camera, format: 'json'), params: { camera: { metadata: value } }, as: :json
        assert_response :ok
        assert_equal({ 'before' => true }, camera.reload.metadata)
      end
    end
  end

  test 'a json column writable with permit: [] takes an array' do
    with_camera_policy(proc { attribute :metadata, writable: { permit: [] } }) do
      post cameras_path(format: 'json'), params: { camera: { make: 'Leica', metadata: [1, 'two'] } }, as: :json
      assert_response :created
      assert_equal [1, 'two'], Camera.last.reload.metadata
    end
  end

  test "a json column that isn't writable isn't written" do
    with_camera_policy(proc { attribute :metadata }) do
      post cameras_path(format: 'json'), params: { camera: { make: 'Leica', metadata: { 'a' => 1 } } }, as: :json
      assert_response :created
      assert_nil Camera.last.metadata
    end
  end

  test 'a json column writable only on create is not written on update' do
    with_camera_policy(proc { attribute :metadata, writable: { on: :create } }) do
      post cameras_path(format: 'json'), params: { camera: { make: 'Leica', metadata: { 'a' => 1 } } }, as: :json
      assert_response :created
      camera = Camera.last
      assert_equal({ 'a' => 1 }, camera.reload.metadata)

      patch camera_path(camera, format: 'json'), params: { camera: { metadata: { 'a' => 2 } } }, as: :json
      assert_response :ok
      assert_equal({ 'a' => 1 }, camera.reload.metadata)
    end
  end

  test 'a permit on a json column takes the place of an object' do
    with_camera_policy(proc { attribute :metadata, writable: [:a] }) do
      post cameras_path(format: 'json'), params: { camera: { make: 'Leica', metadata: { 'a' => 1, 'b' => 2 } } }, as: :json
      assert_response :created
      assert_equal({ 'a' => 1 }, Camera.last.reload.metadata)

      post cameras_path(format: 'json'), params: { camera: { make: 'Leica', metadata: [{ 'a' => 1, 'b' => 2 }] } }, as: :json
      assert_response :created
      assert_equal [{ 'a' => 1 }], Camera.last.reload.metadata

      post cameras_path(format: 'json'), params: { camera: { make: 'Leica', metadata: 'x' } }, as: :json
      assert_response :created
      assert_nil Camera.last.reload.metadata
    end
  end

  test 'a nested record writes an object to a json column its Policy makes writable' do
    camera_policy = Class.new(StandardAPI::Policy) { attributes :make, :metadata, writable: true }
    photo_policy = Class.new(PhotoPolicy) { writable :camera, policy: camera_policy }
    value = { 'a' => [1, { 'b' => nil }], 'c' => [[2, 3]], 'd' => 'x' }

    with_model_policy(Photo, photo_policy) do
      post photos_path, params: { photo: { camera: { make: 'Sony', metadata: value } } }, as: :json
      assert_response :created
      camera = Photo.last.camera
      assert_equal value, camera.reload.metadata

      put photo_path(Photo.last), params: { photo: { camera: { id: camera.id, metadata: [{ 'c' => 4 }] } } }, as: :json
      assert_response :ok
      assert_equal value, camera.reload.metadata
    end
  end

  test "a nested record doesn't write a json column its Policy doesn't make writable" do
    camera_policy = Class.new(StandardAPI::Policy) { attribute :make, writable: true; attribute :metadata }
    photo_policy = Class.new(PhotoPolicy) { writable :camera, policy: camera_policy }

    with_model_policy(Photo, photo_policy) do
      post photos_path, params: { photo: { camera: { make: 'Sony', metadata: { 'a' => 1 } } } }, as: :json
      assert_response :created
      assert_nil Photo.last.camera.reload.metadata
    end
  end

end
