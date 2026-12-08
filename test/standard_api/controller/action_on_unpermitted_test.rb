require 'standard_api/test_helper'

# PropertyPolicy makes name, size and the accounts writable, not created_at.
# AccountPolicy makes name and property_id writable, not email.
class ControllerActionOnUnpermittedTest < ActionDispatch::IntegrationTest

  def with_action(action)
    was = StandardAPI.action_on_unpermitted_parameters
    StandardAPI.action_on_unpermitted_parameters = action
    yield
  ensure
    StandardAPI.action_on_unpermitted_parameters = was
  end

  def update(property, attributes)
    patch property_path(property), params: { property: attributes }, as: :json
  end

  test "config.standard_api.action_on_unpermitted_parameters sets it" do
    assert_equal :log, Rails.application.config.standard_api.action_on_unpermitted_parameters
    assert_equal :log, StandardAPI.action_on_unpermitted_parameters
  end

  test ":raise refuses an unwritable param with a 400 and writes nothing" do
    property = create(:property, name: 'Old')

    with_action(:raise) do
      update(property, { name: 'New', created_at: 1.year.ago })
      assert_response :bad_request
      assert_equal 'found unpermitted parameter: "created_at"', response.body
    end
    assert_equal 'Old', property.reload.name
  end

  test ":raise refuses a value of a shape the attribute doesn't take" do
    property = create(:property, name: 'Old')

    with_action(:raise) do
      update(property, { name: { first: 'New' } })
      assert_response :bad_request
      assert_equal 'found unpermitted parameter: "name"', response.body
    end
    assert_equal 'Old', property.reload.name
  end

  test ":raise refuses on create too" do
    with_action(:raise) do
      assert_no_difference 'Property.count' do
        post properties_path, params: { property: { name: 'New', created_at: 1.year.ago } }, as: :json
      end
      assert_response :bad_request
    end
  end

  test ":raise refuses an unwritable param of a nested record" do
    property = create(:property)

    with_action(:raise) do
      assert_no_difference 'Account.count' do
        update(property, { accounts: [{ name: 'Acme', email: 'a@example.com' }] })
      end
      assert_response :bad_request
      assert_equal 'found unpermitted parameter: "email"', response.body
    end
  end

  test ":raise doesn't refuse a writable association's keys" do
    property = create(:property)
    account = create(:account)

    with_action(:raise) do
      update(property, { size: 10, accounts: [{ name: 'Acme' }] })
      assert_response :ok
      update(property, { account_ids: [account.id] })
      assert_response :ok
    end
    assert_equal [account.id], property.reload.account_ids
  end

  test ":raise refuses a key outside a permit: shape" do
    with_camera_policy(proc { attribute :make, writable: true; attribute :metadata, writable: { permit: [:a] } }) do
      with_action(:raise) do
        assert_no_difference 'Camera.count' do
          post cameras_path(format: 'json'), params: { camera: { make: 'Leica', metadata: { a: 1, b: 2 } } }, as: :json
        end
        assert_response :bad_request
        assert_equal 'found unpermitted parameter: "metadata[b]"', response.body

        post cameras_path(format: 'json'), params: { camera: { make: 'Leica', metadata: { a: 1 } } }, as: :json
        assert_response :created
        assert_equal({ 'a' => 1 }, Camera.last.metadata)
      end
    end
  end

  test ":raise doesn't make limit, where or include raise" do
    create(:property)

    with_action(:raise) do
      get properties_path(format: 'json'), params: { limit: 1, where: { id: 1 }, include: ['accounts'] }
      assert_response :ok
    end
  end

  test ":log drops it and logs it as strong parameters do" do
    property = create(:property, name: 'Old')
    created_at = property.created_at
    events = []
    subscriber = ActiveSupport::Notifications.subscribe('unpermitted_parameters.action_controller') do |event|
      events << event.payload[:keys]
    end

    with_action(:log) do
      update(property, { name: 'New', created_at: 1.year.ago })
      assert_response :ok
    end
    property.reload
    assert_equal 'New', property.name
    assert_equal created_at.to_i, property.created_at.to_i
    assert_equal [['created_at']], events
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  test "false drops it" do
    property = create(:property, name: 'Old')
    created_at = property.created_at

    with_action(false) do
      update(property, { name: 'New', created_at: 1.year.ago })
      assert_response :ok
    end
    property.reload
    assert_equal 'New', property.name
    assert_equal created_at.to_i, property.created_at.to_i
  end

  test "a limit that isn't a number is a 400" do
    get properties_path(format: 'json'), params: { limit: { a: 1 } }
    assert_response :bad_request
  end

end
