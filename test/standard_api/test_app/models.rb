# = Models

class Account < ActiveRecord::Base
  validates :email, format: /.+@.+/, allow_nil: true
  has_many :photos, -> { order(:created_at) }
  belongs_to :property
  belongs_to :subject, polymorphic: true
  # Named like Property#owner, an Account, to include both under a polymorphic
  # association
  belongs_to :owner, class_name: "Property", foreign_key: :property_id, optional: true
end

class Photo < ActiveRecord::Base
  belongs_to :account, counter_cache: true
  has_and_belongs_to_many :properties
  has_one :camera
end

class Document < ActiveRecord::Base
  attr_accessor :file

  # An attribute without a column, rendered with the columns
  attribute :page_count, :integer, default: 1

  enum :level, { public: 0, secret: 1 }, suffix: true
  enum :rating, { poor: 0, ok: 1, good: 2 }
end

class Pdf < Document
end

class Property < ActiveRecord::Base
  has_and_belongs_to_many :photos
  has_many :accounts
  has_one :landlord, class_name: 'Account'
  # Named like Account#owner, a Property
  has_one :owner, class_name: 'Account'
  has_one :document_attachments, class_name: "Attachment", as: :record, inverse_of: :record
  has_one :document, through: "document_attachments"
  
  accepts_nested_attributes_for :photos

  def english_name
    'A Name'
  end

  # Numericality Validation
  validates :numericality, numericality: {
    greater_than: 1,
    greater_than_or_equal_to: 2,
    equal_to: 2,
    less_than_or_equal_to: 2,
    less_than: 3,
    other_than: 0,
    even: true,
    in: 1..3
  }

  validates :name, presence: true
  validates :build_type, inclusion: {in: ['concrete', 'metal', 'brick'], allow_nil: true}
  validates :agree_to_terms, acceptance: true
  validates :phone_number, format: /\d{3}-\d{3}-\d{4}/, length: {minimum: 9, maximum: 12, allow_blank: true}
  
end

class LSNType < ActiveRecord::Type::Value

  def type
    :lsn
  end

  def cast_value(value)
    case value
    when Integer
      [value].pack('N')
    else
      value&.to_s&.b
    end
  end

  def serialize(value)
    if ActiveRecord::Base.connection.adapter_name == "PostgreSQL"
      PG::TextEncoder::Bytea.new.encode(value)
    else
      value
    end
  end

  def deserialize(value)
    return nil if value.nil?
    if ActiveRecord::Base.connection.adapter_name == "PostgreSQL"
      PG::TextDecoder::Bytea.new.decode(value).unpack1('N')
    else
      value.unpack1('N')
    end
  end

end

class Reference < ActiveRecord::Base
  belongs_to :subject, polymorphic: true

  attribute :custom_binary, LSNType.new
end

class Document < ActiveRecord::Base
  self.inheritance_column = nil
  attr_accessor :file
end

class Attachment < ActiveRecord::Base
  belongs_to :record, polymorphic: true
  belongs_to :document
end

class Camera < ActiveRecord::Base
  belongs_to :photo, optional: true
  has_one :accessory

  validates :make, presence: true

  # Not a column: a Policy adds it with a type
  attr_accessor :serial_last4
  validates :serial_last4, length: { maximum: 4 }

  # An include that resolves to a plain Hash rather than a record, so there is
  # no partial to apply excludes for it.
  def specs
    { 'sensor' => 'CMOS', 'serial' => 'SN-123' }
  end

  # Includes that take the params a request nests in them, and say what
  # they were called with
  def history(filter = :none)
    {
      'filter' => filter.respond_to?(:to_unsafe_h) ? filter.to_unsafe_h : filter,
      'class' => filter.class.name,
      'keys' => filter.respond_to?(:keys) ? filter.keys.map { |key| key.class.name }.uniq : []
    }
  end

  # Records an include can return, given params
  def photos_by_format(filter = {})
    Photo.where(format: filter[:format])
  end

  # Includes that resolve to a record, and to records, without an association
  def owner
    photo&.account
  end

  def owners
    [owner].compact
  end

  def owners_relation
    Account.where(id: photo&.account_id)
  end

  # An include that resolves to a model that isn't an ActiveRecord
  def lens
    Lens.new(mount: 'M', serial: 'L-1')
  end

  # An include that resolves to an object that isn't a model
  def strap
    Strap.new('leather')
  end

  # Includes that resolve to plain JSON data
  def shutter_count
    42
  end

  def settings
    {
      'mode' => :manual,
      'iso' => [100, 200.5, nil, true, false],
      'calibrated_on' => Date.new(2020, 1, 2),
      'serviced_at' => Time.utc(2021, 3, 4, 5, 6, 7),
      'lenses' => [{ 'mount' => 'M' }],
      'interval' => 5.minutes,
      'tags' => Set['street', :travel]
    }
  end

  # Includes that resolve to a record inside a Hash, and among other values in
  # an Array
  def owner_summary
    { 'owner' => owner }
  end

  def owner_and_count
    [owner, 1]
  end

  def owner_set
    Set[owner]
  end
end

class Lens
  include ActiveModel::Model
  attr_accessor :mount, :serial
end

Strap = Struct.new(:material)

# Single table inheritance: an accessory is loaded as an Accessory or as a Flash,
# each rendered with its own Policy (AccessoryPolicy and FlashPolicy).
class Accessory < ActiveRecord::Base
  belongs_to :camera, optional: true
end

class Flash < Accessory
end

class UuidModel < ActiveRecord::Base
end

# Written through NotesController, whose Policy StandardAPI::TestCase is run
# against
class Note < ActiveRecord::Base
end

# = Create/recreate database and migration
db_config = ActiveRecord::Base.connection_db_config
ActiveRecord::Tasks::DatabaseTasks.drop(db_config)
ActiveRecord::Tasks::DatabaseTasks.create(db_config)

class CreateModelTables < ActiveRecord::Migration[6.0]

  def self.up

    if connection.adapter_name == "PostgreSQL" || (connection.respond_to?(:mariadb?) && connection.mariadb?)
      comment = "test comment"
      exec_query(<<-SQL, "SQL")
        COMMENT ON DATABASE #{quote_column_name(current_database)} IS #{quote(comment)};
      SQL
    end

    create_table "accounts", force: :cascade do |t|
      t.string   'name',                 limit: 255
      t.string   'email',                limit: 255
      t.integer  'property_id'
      t.integer  "subject_id"
      t.string   "subject_type"
      t.datetime "property_cached_at"
      t.datetime "subject_cached_at"
      t.integer  'photos_count', null: false, default: 0
      t.datetime "created_at",                         null: false
    end

    create_table "landlords", force: :cascade do |t|
      t.string  "name"
    end

    create_table "photos", force: :cascade do |t|
      t.integer  "account_id"
      t.integer  "property_id"
      t.string   "format",                 limit: 255
      t.datetime "created_at",                         null: false
    end

    create_table "properties", force: :cascade do |t|
      t.string   "name",                 limit: 255
      if connection.adapter_name == "PostgreSQL"
        t.string "aliases",              default: [],   array: true
      else
        t.string "aliases"
      end
      t.text     "description"
      t.integer  "constructed"
      t.decimal  "size"
      t.datetime "created_at",                         null: false
      t.boolean  "active",             default: false
      t.integer  "numericality",       default: 2
      t.string   "build_type"
      t.boolean  "agree_to_terms", default: true
      t.string   "phone_number", default: '999-999-9999'
    end

    create_table "references", force: :cascade do |t|
      t.integer  "subject_id"
      t.string   "subject_type",         limit: 255
      t.binary   "sha"
      t.binary   "custom_binary"
      t.string   "key"
      t.string   "value"
    end

    create_table "photos_properties", force: :cascade do |t|
      t.integer  "photo_id"
      t.integer  "property_id"
      t.index ["photo_id", "property_id"], unique: true
    end

    create_table "landlords_properties", force: :cascade do |t|
      t.integer  "landlord_id"
      t.integer  "property_id"
    end

    create_table "documents", force: :cascade, comment: 'I <3 Documents' do |t|
      t.integer  'level', limit: 2, null: false, default: 0
      t.integer  'rating', limit: 2, comment: 'Ratings are 1-10, where 10 is great'
      t.string   'type'
    end

    create_table "cameras", force: :cascade do |t|
      t.integer  'photo_id'
      t.string   'make', null: false
      t.boolean  'hidden', null: false, default: false
      t.boolean  'retired', null: false, default: false
      # Enables the `photo` association fragment cache, so the exclude tests
      # exercise the cached render path and not just the uncached one.
      t.datetime 'photo_cached_at'
      # Holds any JSON value (policy/writable_json_test.rb)
      t.json     'metadata'
    end

    create_table "accessories", force: :cascade do |t|
      t.string   'type'
      t.integer  'camera_id'
      t.string   'name'
      t.string   'serial'
    end

    create_table "attachments", force: :cascade do |t|
      t.string  'record_type'
      t.integer  'record_id'
      t.integer  'document_id'
    end

    create_table "notes", force: :cascade do |t|
      t.string   'title'
      t.text     'body'
      t.integer  'author_id'
      t.integer  'rank'
    end

    create_table "uuid_models", id: :uuid, force: :cascade do |t|
      t.string 'title', default: 'recruit'
      t.string 'name', default: -> { 'round(random() * 1000)' }
    end

  end

end
ActiveRecord::Migration.verbose = false
CreateModelTables.up
