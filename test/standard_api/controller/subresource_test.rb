require 'standard_api/test_helper'

class ControllerSubresourceTest < ActionDispatch::IntegrationTest
  
  # add_resource
  test 'Controller#add_resource with has_many' do
    property = create(:property, photos: [])
    photo = create(:photo)

    post "/properties/#{property.id}/photos/#{photo.id}"
    assert_equal property.photos.reload.map(&:id), [photo.id]
    assert_response :created

    assert_raises ActiveRecord::RecordNotFound do
      post "/properties/#{property.id}/photos/9999999"
    end
  end

  test 'Controller#add_resource checks the where param against the Policy of the controller model' do
    property = create(:property, photos: [])
    photo = create(:photo)

    # PhotoPolicy makes account_id filterable, but the where filters properties
    post "/properties/#{property.id}/photos/#{photo.id}", params: { where: { account_id: photo.account_id } }
    assert_response :bad_request
    assert_equal [], property.photos.reload.map(&:id)

    post "/properties/#{property.id}/photos/#{photo.id}", params: { where: { id: property.id } }
    assert_response :created
    assert_equal [photo.id], property.photos.reload.map(&:id)
  end

  test 'Controller#add_resource with has_and_belongs_to_many' do
    photo1 = create(:photo)
    photo2 = create(:photo)
    property = create(:property, photos: [photo1])

    post "/properties/#{property.id}/photos/#{photo2.id}"
    assert_equal property.photos.reload.map(&:id), [photo1.id, photo2.id]
    assert_response :created

    assert_raises ActiveRecord::RecordNotFound do
      post "/properties/#{property.id}/photos/9999999"
    end
  end

  test 'Controller#add_resource with belongs_to' do
    photo = create(:photo)
    account = create(:account)

    post "/photos/#{photo.id}/account/#{account.id}"
    assert_equal photo.reload.account_id, account.id
    assert_response :created
  end

  test 'Controller#add_resource with has_one' do
    photo = create(:document)
    property = create(:property)
    post "/properties/#{property.id}/document/#{photo.id}"
    assert_equal property.reload.document, photo
    assert_response :created
  end
  
  test 'Controller#add_resource that is already there' do
    photo = create(:photo)
    property = create(:property, photos: [photo])

    post "/properties/#{property.id}/photos/#{photo.id}"
    assert_response :bad_request
    assert_equal JSON(response.body), {
      "errors" => [
        "Relationship between Property and Photo violates unique constraints"
      ]
    }

    assert_raises ActiveRecord::RecordNotFound do
      post "/properties/#{property.id}/photos/9999999"
    end
  end

  # create_resource
  test 'Controller#create_resource with has_many' do
    property = create(:property, photos: [])
    photo = build(:photo)

    post "/properties/#{property.id}/photos", params: { photo: photo.attributes }, as: :json
    assert_equal property.photos.reload.map(&:id), [JSON.parse(response.body)['id']]
    assert_equal property.photos.count, 1
    assert_response :created
  end

  test 'Controller#create_resource with has_and_belongs_to_many' do
    photo1 = create(:photo)
    photo2 = build(:photo)
    property = create(:property, photos: [photo1])

    post "/properties/#{property.id}/photos", params: { photo: photo2.attributes }, as: :json
    assert_equal property.photos.reload.map(&:id).sort, [photo1.id, JSON.parse(response.body)['id']].sort
    assert_equal property.photos.count, 2
    assert_response :created
  end

  test 'Controller#create_resource with belongs_to' do
    photo = create(:photo)
    account = build(:account)

    post "/photos/#{photo.id}/account", params: { account: account.attributes }, as: :json
    assert_equal photo.reload.account_id, JSON.parse(response.body)['id']
    assert_response :created
  end

  test 'Controller#create_resource with has_one' do
    account = build(:account)
    property = create(:property)
    post "/properties/#{property.id}/landlord", params: { account: account.attributes }, as: :json
    assert_equal property.reload.landlord.id, JSON.parse(response.body)['id']
    assert_equal property.reload.landlord.name, account.name
    assert_response :created
  end

  # remove_resource
  test 'Controller#remove_resource' do
    photo = create(:photo)
    property = create(:property, photos: [photo])
    assert_equal property.photos.reload, [photo]
    delete "/properties/#{property.id}/photos/#{photo.id}"
    assert_equal property.photos.reload, []
    assert_response :no_content

    assert_raises ActiveRecord::RecordNotFound do
      delete "/properties/#{property.id}/photos/9999999"
    end
  end

  test 'Controller#remove_resource with has_one' do
    photo = create(:document)
    property = create(:property, document: photo)
    assert_equal property.document, photo
    delete "/properties/#{property.id}/document/#{photo.id}"
    assert_nil property.reload.document
    assert_response :no_content
  end

  test 'Controller#remove_resource with belongs_to' do
    account = create(:account)
    photo = create(:photo, account: account)

    delete "/photos/#{photo.id}/account/#{account.id}"
    assert_nil photo.reload.account_id
    assert_response :no_content
  end

  test 'Controller#remove_resource with belongs_to unless not match' do
    account1 = create(:account)
    account2 = create(:account)
    photo = create(:photo, account: account1)

    delete "/photos/#{photo.id}/account/#{account2.id}"
    assert_equal photo.reload.account_id, account1.id
    assert_response :not_found
  end

  test 'Controller#remove_resource with belongs_to unless not match and is nil' do
    account = create(:account)
    photo = create(:photo)

    delete "/photos/#{photo.id}/account/#{account.id}"
    assert_nil photo.reload.account_id
    assert_response :not_found
  end

  # The Policy of the parent
  test 'the relationship routes reject an association the Policy does not declare' do
    property = create(:property)
    account = create(:account)

    # owner is an association of Property its Policy leaves out
    post "/properties/#{property.id}/owner/#{account.id}"
    assert_response :bad_request
    assert_nil property.reload.owner

    post "/properties/#{property.id}/owner", params: { account: { name: 'Owner' } }, as: :json
    assert_response :bad_request

    delete "/properties/#{property.id}/owner/#{account.id}"
    assert_response :bad_request

    post "/properties/#{property.id}/nonsense/#{account.id}"
    assert_response :bad_request
  end

  test 'the relationship routes reject a polymorphic association' do
    reference = create(:reference)
    property = create(:property)

    post "/references/#{reference.id}/subject/#{property.id}"
    assert_response :bad_request
  end

  test 'the relationship routes reject an association the Policy declares but does not make writable' do
    property = create(:property, photos: [])
    photo = create(:photo)
    policy = Class.new(PropertyPolicy) { association :photos, writable: false }

    with_model_policy(Property, policy) do
      post "/properties/#{property.id}/photos/#{photo.id}"
      assert_response :bad_request

      post "/properties/#{property.id}/photos", params: { photo: { format: 'jpg' } }, as: :json
      assert_response :bad_request
    end
    assert_equal [], property.photos.reload

    property.photos << photo
    with_model_policy(Property, policy) do
      delete "/properties/#{property.id}/photos/#{photo.id}"
      assert_response :bad_request
    end
    assert_equal [photo], property.photos.reload
  end

  test 'the relationship routes reject an association only writable on create' do
    property = create(:property, photos: [])
    photo = create(:photo)
    policy = Class.new(PropertyPolicy) { association :photos, writable: { on: :create } }

    with_model_policy(Property, policy) do
      post "/properties/#{property.id}/photos/#{photo.id}"
      assert_response :bad_request

      post "/properties/#{property.id}/photos", params: { photo: { format: 'jpg' } }, as: :json
      assert_response :bad_request
    end
    assert_equal [], property.photos.reload
  end

  # The mask of the subresource's model
  test 'Controller#add_resource does not find a record the mask hides' do
    property = create(:property, photos: [])
    photo = create(:photo)

    assert_raises ActiveRecord::RecordNotFound do
      post "/properties/#{property.id}/photos/#{photo.id}", headers: { 'X-Hide-Table' => 'photos' }
    end
    assert_equal [], property.photos.reload

    document = create(:document)
    assert_raises ActiveRecord::RecordNotFound do
      post "/properties/#{property.id}/document/#{document.id}", headers: { 'X-Hide-Table' => 'documents' }
    end
    assert_nil property.reload.document

    photo = create(:photo, account: nil)
    account = create(:account)
    assert_raises ActiveRecord::RecordNotFound do
      post "/photos/#{photo.id}/account/#{account.id}", headers: { 'X-Hide-Table' => 'accounts' }
    end
    assert_nil photo.reload.account_id
  end

  test 'Controller#remove_resource does not find a record the mask hides or the collection lacks' do
    photo = create(:photo)
    property = create(:property, photos: [photo])

    assert_raises ActiveRecord::RecordNotFound do
      delete "/properties/#{property.id}/photos/#{photo.id}", headers: { 'X-Hide-Table' => 'photos' }
    end
    assert_equal [photo], property.photos.reload

    other = create(:photo)
    assert_raises ActiveRecord::RecordNotFound do
      delete "/properties/#{property.id}/photos/#{other.id}"
    end

    account = create(:account)
    photo = create(:photo, account: account)
    assert_raises ActiveRecord::RecordNotFound do
      delete "/photos/#{photo.id}/account/#{account.id}", headers: { 'X-Hide-Table' => 'accounts' }
    end
    assert_equal account.id, photo.reload.account_id
  end

  # What create_resource writes
  test 'Controller#create_resource writes what the Policy of the subresource makes writable' do
    property = create(:property, photos: [])
    account = create(:account)

    # PhotoPolicy doesn't make created_at writable
    post "/properties/#{property.id}/photos", params: { photo: { format: 'jpg', account_id: account.id, created_at: 1.year.ago } }, as: :json
    assert_response :created

    photo = property.photos.reload.sole
    assert_equal ['jpg', account.id], [photo.format, photo.account_id]
    assert_in_delta Time.now, photo.created_at, 60
  end

  test 'Controller#create_resource writes with the writable policy of the association, its assigns and before_writes' do
    property = create(:property, photos: [])
    account = create(:account)
    assigned = create(:account)
    nested = Class.new(StandardAPI::Policy) do
      attributes :id, :account_id, :format
      attribute :format, writable: true
      assign :account_id, with: -> { assigned.id }
      before_write { |params| params[:format] = params[:format].upcase if params[:format] }
    end
    policy = Class.new(PropertyPolicy) { association :photos, writable: { policy: nested } }

    with_model_policy(Property, policy) do
      post "/properties/#{property.id}/photos", params: { photo: { format: 'jpg', account_id: account.id } }, as: :json
    end
    assert_response :created

    photo = property.photos.reload.sole
    assert_equal ['JPG', assigned.id], [photo.format, photo.account_id]
  end

  test 'Controller#create_resource is rejected by a before_write of the writable policy' do
    property = create(:property, photos: [])
    nested = Class.new(StandardAPI::Policy) do
      attributes :id, :format, writable: true
      before_write { |params| raise StandardAPI::UnpermittedParameters.new(['format']) if params[:format] == 'gif' }
    end
    policy = Class.new(PropertyPolicy) { association :photos, writable: { policy: nested } }

    with_model_policy(Property, policy) do
      post "/properties/#{property.id}/photos", params: { photo: { format: 'gif' } }, as: :json
    end
    assert_response :bad_request
    assert_equal [], property.photos.reload
  end

  test 'Controller#create_resource renders the new record with the policy of the association' do
    property = create(:property, photos: [])
    without_format = Class.new(PhotoPolicy) { remove :format }
    policy = Class.new(PropertyPolicy) { association :photos, policy: without_format, writable: { policy: PhotoPolicy } }

    with_model_policy(Property, policy) do
      post "/properties/#{property.id}/photos", params: { photo: { format: 'jpg' } }, as: :json
    end
    assert_response :created
    assert_equal 'jpg', property.photos.reload.sole.format
    assert_not JSON.parse(response.body).key?('format')
  end

end
