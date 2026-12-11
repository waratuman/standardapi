require 'standard_api/test_helper'

# Selects are checked against CamerasController::Policy, which makes id and
# make filterable, and the photo association, through which PhotoPolicy
# decides. It renders photo_cached_at, but doesn't make it filterable.
class ControllerCalculateTest < ActionDispatch::IntegrationTest

  def calculate(params)
    get calculate_cameras_path(format: :json), params: params
    assert_response :ok
    JSON(response.body)
  end

  def assert_unpermitted(params, message = nil)
    get calculate_cameras_path(format: :json), params: params
    assert_response :bad_request, params.inspect
    assert_equal message, response.body if message
  end

  test "count(*) and a filterable column are calculated" do
    create(:camera, make: 'Leica')
    sony = create(:camera, make: 'Sony')

    assert_equal [2], calculate(select: { count: '*' })
    assert_equal [[2, sony.id]], calculate(select: [{ count: '*' }, { maximum: 'id' }])
    assert_equal [2], calculate(select: { count: { distinct: 'make' } })
  end

  test "a column the Policy doesn't make filterable is rejected" do
    create(:camera, photo_cached_at: Time.now)

    assert_unpermitted({ select: { maximum: 'photo_cached_at' } }, 'found unpermitted parameter: "select[maximum]"')
    assert_unpermitted({ select: { count: { distinct: 'photo_cached_at' } } })
    assert_unpermitted({ select: { maximum: 'nonexistent' } })
  end

  test "a column the Policy doesn't declare is rejected" do
    create(:property, size: 10)

    with_model_policy(Property, Class.new(StandardAPI::Policy) { attribute :id, filterable: true }) do
      get calculate_properties_path(format: :json), params: { select: { maximum: 'size' } }
      assert_response :bad_request

      get calculate_properties_path(format: :json), params: { select: { maximum: 'id' } }
      assert_response :ok
    end
  end

  test "association.column needs the association filterable and joined, and the column filterable" do
    photo = create(:photo)
    create(:camera, photo: photo)

    assert_equal [photo.id], calculate(select: { maximum: 'photo.id' }, join: 'photo')
    assert_not controller.instance_variable_defined?(:@model)

    # Not joined, or joined by another name
    assert_unpermitted({ select: { maximum: 'photo.id' } })
    assert_unpermitted({ select: { maximum: 'photos.id' }, join: 'photo' })
    # PhotoPolicy doesn't make format filterable
    assert_unpermitted({ select: { maximum: 'photo.format' }, join: 'photo' })
    assert_unpermitted({ select: { maximum: 'photo.id.x' }, join: 'photo' })
    assert_unpermitted({ select: { maximum: 'id.' } })
  end

  test "an association the Policy doesn't make filterable is rejected" do
    create(:property, photos: [create(:photo)])

    # PropertyPolicy makes accounts filterable, not photos
    get calculate_properties_path(format: :json), params: { select: { maximum: 'photos.id' }, join: 'photos' }
    assert_response :bad_request
  end

  test "a constant name in the dotted form is rejected" do
    create(:camera)

    assert_unpermitted({ select: { maximum: 'Account.id' } })
    assert_unpermitted({ select: { maximum: 'accounts.id' } })
    assert_unpermitted({ select: { maximum: 'Accounts.id' }, join: 'Accounts' })
    assert_unpermitted({ select: { maximum: 'sessions.id' } })
  end

  test "a malformed select is rejected" do
    assert_unpermitted({ select: 'id' }, 'found unpermitted parameter: "select"')
    assert_unpermitted({ select: ['count'] })
    assert_unpermitted({ select: { median: 'id' } }, 'found unpermitted parameter: "select[median]"')
    assert_unpermitted({ select: { COUNT: '*' } })
    assert_unpermitted({ select: { count: ['id'] } })
    assert_unpermitted({ select: { count: { distinct: 'id', other: 'id' } } })
    assert_unpermitted({ select: { count: { distinct: ['id'] } } })
    assert_unpermitted({ select: { count: { expression: 'id' } } })
    # Only a plain count takes *
    assert_unpermitted({ select: { maximum: '*' } })
    assert_unpermitted({ select: { count: { distinct: '*' } } })
  end

end
