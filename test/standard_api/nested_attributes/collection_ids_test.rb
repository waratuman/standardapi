require 'standard_api/test_helper'

# A writable collection takes its records' ids, ie. account_ids, which
# are found through the mask and written with the nested Policy
module NestedAttributes
  class CollectionIdsTest < ActionDispatch::IntegrationTest
    include StandardAPI::Helpers

    # Hide +table+'s rows from PropertiesController for the block
    def with_masked(table)
      PropertiesController.send(:define_method, :mask_for) do |table_name|
        { id: -1 } if table_name.to_s == table
      end
      yield
    ensure
      PropertiesController.send(:remove_method, :mask_for)
    end

    test 'has_many ids set the collection' do
      kept, added = create(:account), create(:account)
      removed = create(:account)
      property = create(:property, accounts: [kept, removed])

      put property_path(property), params: { property: { account_ids: [kept.id, added.id] } }, as: :json

      assert_response :ok
      assert_equal [kept.id, added.id].sort, property.reload.accounts.map(&:id).sort
    end

    test 'has_many ids of an empty array or null clear the collection' do
      [[], nil].each do |ids|
        property = create(:property, accounts: [create(:account)])

        put property_path(property), params: { property: { account_ids: ids } }, as: :json

        assert_response :ok
        assert_equal [], property.reload.accounts, ids.inspect
      end
    end

    test 'habtm ids set the collection' do
      photo = create(:photo)
      property = create(:property, photos: [create(:photo)])

      put property_path(property), params: { property: { photo_ids: [photo.id] } }, as: :json

      assert_response :ok
      assert_equal [photo.id], property.reload.photos.map(&:id)
    end

    test "update refuses a has_many id the mask hides" do
      account = create(:account, property: create(:property))
      property = create(:property)

      with_masked('accounts') do
        assert_raises(ActiveRecord::RecordNotFound) do
          put property_path(property), params: { property: { account_ids: [account.id] } }, as: :json
        end
      end

      assert_equal [], property.reload.accounts
      assert_not_equal property.id, account.reload.property_id
    end

    test "create refuses a has_many id the mask hides" do
      account = create(:account)

      with_masked('accounts') do
        assert_no_difference 'Property.count' do
          assert_raises(ActiveRecord::RecordNotFound) do
            post properties_path, params: { property: { name: 'Taken', account_ids: [account.id] } }, as: :json
          end
        end
      end

      assert_nil account.reload.property_id
    end

    test "update refuses a habtm id the mask hides" do
      photo = create(:photo)
      property = create(:property, photos: [])

      with_masked('photos') do
        assert_raises(ActiveRecord::RecordNotFound) do
          put property_path(property), params: { property: { photo_ids: [photo.id] } }, as: :json
        end
      end

      assert_equal [], property.reload.photos
    end

    test "ids are written with the association's writable Policy" do
      refuse = Class.new(AccountPolicy) do
        before_write { |_params| raise StandardAPI::UnpermittedParameters.new([{ account: ['property_id'] }]) }
      end
      policy = Class.new(PropertyPolicy) { association :accounts, writable: { policy: refuse } }
      account = create(:account)
      property = create(:property)

      with_model_policy(Property, policy) do
        put property_path(property), params: { property: { account_ids: [account.id] } }, as: :json
      end

      assert_response :bad_request
      assert_nil account.reload.property_id
    end

    test 'ids that are not an array of scalars are dropped' do
      account = create(:account)
      property = create(:property, accounts: [account])

      [{ 'a' => 1 }, [{ 'id' => account.id }], account.id].each do |ids|
        put property_path(property), params: { property: { account_ids: ids } }, as: :json

        assert_response :ok
        assert_equal [account.id], property.reload.accounts.map(&:id), ids.inspect
      end
    end

    test "a has_many's foreign key isn't taken on the parent" do
      reported = []
      subscriber = ActiveSupport::Notifications.subscribe('unpermitted_parameters.action_controller') { |*, payload| reported << payload[:keys] }
      ActionController::Parameters.stubs(:action_on_unpermitted_parameters).returns(:log)

      # accounts and landlord, a has_one, both have property_id on Account
      policy = Class.new(PropertyPolicy) { association :landlord, writable: true }
      params = with_model_policy(Property, policy) do
        PropertiesController.new.send(:filter_model_params, Property.new, ActionController::Parameters.new(name: 'A', property_id: 1, landlord_ids: [1]))
      end

      assert_equal({ 'name' => 'A' }, params.to_h)
      assert_equal [['property_id', 'landlord_ids']], reported
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    test "PUT update drops a has_many's foreign key sent to the parent" do
      property = create(:property, name: 'Old')

      put property_path(property), params: { property: { name: 'New', property_id: property.id } }, as: :json

      assert_response :ok
      assert_equal 'New', property.reload.name
    end
  end
end
