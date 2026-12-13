require 'standard_api/test_helper'

module NestedAttributes
  # A nested record sent with an id is found as #mask lets the requester see
  # it, and written with its Policy even when only its id is sent
  class NestedIdsTest < ActionDispatch::IntegrationTest
    include StandardAPI::Helpers

    # Mask the rows of +table+ with +mask+, and no others
    def mask(controller, table, mask)
      controller.any_instance.stubs(:mask_for).returns(nil)
      controller.any_instance.stubs(:mask_for).with(table).returns(mask)
    end

    # = has_many

    test 'a has_many record the mask hides is not found by id' do
      property = create(:property)
      hidden = create(:account, name: 'Hidden')
      mask(PropertiesController, :accounts, { name: 'Visible' })

      assert_raises ActiveRecord::RecordNotFound do
        put property_path(property), params: { property: { accounts: [{ id: hidden.id, name: 'Stolen' }] } }, as: :json
      end
      hidden.reload
      assert_equal 'Hidden', hidden.name
      assert_nil hidden.property_id
    end

    test 'a has_many record the mask hides is not attached by id alone' do
      property = create(:property)
      visible = create(:account, name: 'Visible')
      hidden = create(:account, name: 'Hidden')
      mask(PropertiesController, :accounts, { name: 'Visible' })

      assert_raises ActiveRecord::RecordNotFound do
        put property_path(property), params: { property: { accounts: [{ id: visible.id }, { id: hidden.id }] } }, as: :json
      end
      assert_nil hidden.reload.property_id
      assert_nil visible.reload.property_id
    end

    test 'a has_many record the mask shows is attached by id alone' do
      property = create(:property)
      visible = create(:account, name: 'Visible')
      mask(PropertiesController, :accounts, { name: 'Visible' })

      put property_path(property), params: { property: { accounts: [{ id: visible.id }] } }, as: :json

      assert_response :ok
      assert_equal [visible.id], property.reload.accounts.map(&:id)
    end

    # = has_and_belongs_to_many

    test 'a has_and_belongs_to_many record the mask hides is not attached by id' do
      property = create(:property)
      hidden = create(:photo, format: 'image/gif')
      mask(PropertiesController, :photos, { format: 'image/png' })

      assert_raises ActiveRecord::RecordNotFound do
        put property_path(property), params: { property: { photos: [{ id: hidden.id }] } }, as: :json
      end
      assert_raises ActiveRecord::RecordNotFound do
        put property_path(property), params: { property: { photos: [{ id: hidden.id, format: 'image/png' }] } }, as: :json
      end
      assert_not_includes property.reload.photo_ids, hidden.id
      assert_equal 'image/gif', hidden.reload.format
    end

    # = has_one

    test 'a has_one record the mask hides is not found by id' do
      photo = create(:photo)
      hidden = create(:camera, make: 'Leica')
      mask(PhotosController, :cameras, { make: 'Sony' })

      assert_raises ActiveRecord::RecordNotFound do
        put photo_path(photo), params: { photo: { camera: { id: hidden.id, make: 'Nokia' } } }, as: :json
      end
      hidden.reload
      assert_equal 'Leica', hidden.make
      assert_nil hidden.photo_id
    end

    # = belongs_to

    test 'a belongs_to record the mask hides is not found by id' do
      photo = create(:photo, account: nil)
      hidden = create(:account, name: 'Hidden')
      mask(PhotosController, :accounts, { name: 'Visible' })

      assert_raises ActiveRecord::RecordNotFound do
        put photo_path(photo), params: { photo: { account: { id: hidden.id } } }, as: :json
      end
      assert_raises ActiveRecord::RecordNotFound do
        put photo_path(photo), params: { photo: { account: { id: hidden.id, name: 'Stolen' } } }, as: :json
      end
      assert_nil photo.reload.account_id
      assert_equal 'Hidden', hidden.reload.name
    end

    # = The nested Policy

    test "an id alone is refused by the nested record's before_write" do
      property = create(:property)
      locked = create(:account, name: 'Locked')
      policy = Class.new(AccountPolicy) do
        before_write do
          raise StandardAPI::UnpermittedParameters.new(['account']) if record.name == 'Locked'
        end
      end

      with_model_policy(Account, policy) do
        put property_path(property), params: { property: { accounts: [{ id: locked.id }] } }, as: :json
      end

      assert_response :bad_request
      assert_nil locked.reload.property_id
    end

    test "an id alone gets what the nested record's Policy assigns" do
      property = create(:property)
      account = create(:account, name: 'Before')
      policy = Class.new(AccountPolicy) { assign :name, on: :update, with: -> { 'Assigned' } }

      with_model_policy(Account, policy) do
        put property_path(property), params: { property: { accounts: [{ id: account.id }] } }, as: :json
      end

      assert_response :ok
      account.reload
      assert_equal property.id, account.property_id
      assert_equal 'Assigned', account.name
    end

  end
end
