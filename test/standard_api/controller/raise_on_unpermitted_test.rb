require 'standard_api/test_helper'

# PropertyPolicy makes name, size and the accounts writable, not created_at.
# AccountPolicy makes name and property_id writable, not email.
class ControllerRaiseOnUnpermittedTest < ActionDispatch::IntegrationTest

  def with_raise
    PropertiesController.raise_on_unpermitted_parameters = true
    yield
  ensure
    PropertiesController.raise_on_unpermitted_parameters = false
  end

  def update(property, attributes)
    patch property_path(property), params: { property: attributes }, as: :json
  end

  test "an unwritable param is dropped by default" do
    property = create(:property, name: 'Old')
    created_at = property.created_at

    update(property, { name: 'New', created_at: 1.year.ago })
    assert_response :ok
    property.reload
    assert_equal 'New', property.name
    assert_equal created_at.to_i, property.created_at.to_i
  end

  test "with raise_on_unpermitted_parameters an unwritable param is a 400 and nothing is written" do
    property = create(:property, name: 'Old')

    with_raise do
      update(property, { name: 'New', created_at: 1.year.ago })
      assert_response :bad_request
      assert_equal 'found unpermitted parameter: "created_at"', response.body
    end
    assert_equal 'Old', property.reload.name
  end

  test "with raise_on_unpermitted_parameters a value of a shape the attribute doesn't take is a 400" do
    property = create(:property, name: 'Old')

    with_raise do
      update(property, { name: { first: 'New' } })
      assert_response :bad_request
      assert_equal 'found unpermitted parameter: "name"', response.body
    end
    assert_equal 'Old', property.reload.name
  end

  test "with raise_on_unpermitted_parameters it's a 400 on create too" do
    with_raise do
      assert_no_difference 'Property.count' do
        post properties_path, params: { property: { name: 'New', created_at: 1.year.ago } }, as: :json
      end
      assert_response :bad_request
    end
  end

  test "with raise_on_unpermitted_parameters an unwritable param of a nested record is a 400" do
    property = create(:property)

    with_raise do
      assert_no_difference 'Account.count' do
        update(property, { accounts: [{ name: 'Acme', email: 'a@example.com' }] })
      end
      assert_response :bad_request
      assert_equal 'found unpermitted parameter: "email"', response.body
    end
  end

  test "with raise_on_unpermitted_parameters a writable association's keys aren't unpermitted" do
    property = create(:property)
    account = create(:account)

    with_raise do
      update(property, { size: 10, accounts: [{ name: 'Acme' }] })
      assert_response :ok
      update(property, { account_ids: [account.id] })
      assert_response :ok
    end
    assert_equal [account.id], property.reload.account_ids
  end

  test "it's a class attribute, so a controller can set it apart from the rest" do
    assert_equal false, ApplicationController.raise_on_unpermitted_parameters
    with_raise do
      assert_equal true, PropertiesController.raise_on_unpermitted_parameters
      assert_equal false, ApplicationController.raise_on_unpermitted_parameters
    end
  end

end
