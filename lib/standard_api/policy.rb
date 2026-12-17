require 'active_support/core_ext/class/attribute'
require 'active_support/core_ext/hash/keys'

module StandardAPI
  # Declares how a model's attributes and associations are described and
  # rendered. Nest a subclass in the model's controller; StandardAPI::Policies
  # finds it. Like strong parameters, only what it declares is used, so a new
  # column or association stays hidden until it's listed. Types and
  # validations still come from the model.
  #
  #   class PhotosController < ApplicationController
  #     class Policy < StandardAPI::Policy
  #       attributes :id, :created_at, orderable: true
  #       attribute :format
  #       attribute :caption, comment: 'Shown under the photo'
  #       attribute :thumbnail_url, :string
  #       attribute :location, if: :admin?
  #
  #       associations :camera, :properties
  #       association :account, policy: AccountNamePolicy
  #       association :comments, unless: -> { record&.locked? }
  #
  #       attributes_for :account_id do |account_id|
  #         Field.where(account_id: account_id).each do |field|
  #           attribute field.key, field.value_type, comment: field.name
  #         end
  #       end
  #
  #       private
  #
  #       def account_id = record&.account_id
  #     end
  #   end
  #
  # One instance serves a model for the length of a request, on its controller.
  # A method it doesn't define goes to the controller, private ones included.
  class Policy

    # The changes a Policy's declarations make to a model's definitions
    class Builder
      DEFAULTS = {
        name: nil, type: nil, enum: nil, default: nil, primary_key: false,
        null: true, array: false, comment: nil, auto_populated: false,
        read_only: true, required: false, validations: [].freeze,
        autoinclude: true
      }.freeze
      OPTIONS = (DEFAULTS.keys - [:name, :type]).freeze
      ASSOCIATION_OPTIONS = [:policy, :policies, :types, :autoinclude].freeze
      COMPUTED_OPTIONS = [:policy, :policies, :types, :params, :schema, :autoinclude].freeze
      WRITABLE_OPTIONS = [:on, :permit, :policy, :if, :unless].freeze
      ASSIGN_OPTIONS = [:on, :with].freeze
      BEFORE_WRITE_OPTIONS = [:on].freeze

      # +writable+, as standalone +writable+ takes it, as { on:, permit:,
      # policy:, if:, unless: }, or nil when it's false. +permit+ is for an
      # attribute and +policy+ for an association, which it can't tell apart
      # without the model. Raises ArgumentError if it's invalid.
      def self.writable_options(name, writable)
        options = case writable
        when nil, false then return nil
        when true then {}
        when Array then { permit: writable }
        when Hash then writable
        else raise ArgumentError, "#{name} can only be writable: true, false, a strong parameters permit Array, or a Hash of options"
        end

        unknown = options.keys - WRITABLE_OPTIONS
        raise ArgumentError, "unknown writable options for #{name}: #{unknown.join(', ')}" if !unknown.empty?
        if ![nil, :create, :update].include?(options[:on])
          raise ArgumentError, "#{name} can only be writable on: :create or :update"
        end
        if options.key?(:policy) && !(options[:policy].is_a?(Class) && options[:policy] < StandardAPI::Policy)
          raise ArgumentError, "the writable policy of #{name} must be a subclass of StandardAPI::Policy"
        end
        options.slice(:if, :unless).each do |kind, condition|
          if !condition.is_a?(Symbol) && !condition.is_a?(Proc)
            raise ArgumentError, "the writable #{kind} of #{name} must be a Symbol or a Proc"
          end
        end

        options.freeze
      end

      # Raises ArgumentError unless the +policies+ of association +name+, in
      # +options+ as it's declared, are Policy classes, and its +policy+ is a
      # Proc or method name: they're the Policies it can give for a record
      # other than the one it gives for a model
      def self.association_policies_option(name, options)
        return if !options.key?(:policies)

        policies = options[:policies]
        if !policies.is_a?(Array) || !policies.all? { |policy| policy.is_a?(Class) && policy < StandardAPI::Policy }
          raise ArgumentError, "the policies of association #{name} must be an Array of subclasses of StandardAPI::Policy"
        end
        if !options[:policy].is_a?(Proc) && !options[:policy].is_a?(Symbol)
          raise ArgumentError, "association #{name} lists policies:, the Policies its policy: gives per record, so its policy: must be a Proc or a method name"
        end
      end

      # Raises ArgumentError if the +autoinclude+ of +options+, the options of
      # +name+, isn't true or false
      def self.autoinclude_option(name, options)
        return if !options.key?(:autoinclude) || options[:autoinclude] == true || options[:autoinclude] == false

        raise ArgumentError, "the autoinclude of #{name} must be true or false"
      end

      # Raises ArgumentError if the +params+ of +options+, the options of the
      # computed +name+, isn't what +computed+ takes: a strong parameters
      # permit list (an Array), an empty Hash for any params, or a Symbol or
      # Proc that's given them
      def self.association_params_option(name, options)
        return if !options.key?(:params)

        params = options[:params]
        if !params.is_a?(Array) && params != {} && !params.is_a?(Symbol) && !params.is_a?(Proc)
          raise ArgumentError, "the params of method #{name} must be an Array of the params it takes, {} for any, or a Symbol or a Proc given them"
        end
      end

      # Raises ArgumentError if the +schema+ of +options+, the options of the
      # computed +name+, isn't a Hash, or a Symbol or Proc that gives one
      def self.computed_schema_option(name, options)
        return if !options.key?(:schema)

        schema = options[:schema]
        if !schema.is_a?(Hash) && !schema.is_a?(Symbol) && !schema.is_a?(Proc)
          raise ArgumentError, "the schema of method #{name} must be a Hash, or a Symbol or a Proc that gives one"
        end
      end

      # +options+, as +assign+ takes them: { on:, with: }. Raises
      # ArgumentError if they're invalid.
      def self.assign_options(name, options)
        unknown = options.keys - ASSIGN_OPTIONS
        raise ArgumentError, "unknown assign options for #{name}: #{unknown.join(', ')}" if !unknown.empty?
        if !options[:with].is_a?(Symbol) && !options[:with].is_a?(Proc)
          raise ArgumentError, "assign #{name} needs with:, a Symbol or a Proc"
        end
        if ![nil, :create, :update].include?(options[:on])
          raise ArgumentError, "#{name} can only be assigned on: :create or :update"
        end

        options.freeze
      end

      # A +before_write+ of +method+, a Symbol or Proc, or +block+, with
      # +options+, as { with:, on: }. Raises ArgumentError if it's invalid.
      def self.before_write_options(method, block, options)
        if !method.nil? && block
          raise ArgumentError, 'before_write takes a Symbol or a Proc, or a block, not both'
        end
        method ||= block
        if !method.is_a?(Symbol) && !method.is_a?(Proc)
          raise ArgumentError, 'before_write needs a Symbol, a Proc or a block'
        end
        unknown = options.keys - BEFORE_WRITE_OPTIONS
        raise ArgumentError, "unknown before_write options: #{unknown.join(', ')}" if !unknown.empty?
        if ![nil, :create, :update].include?(options[:on])
          raise ArgumentError, 'before_write can only be on: :create or :update'
        end

        { with: method, on: options[:on] }.freeze
      end

      # +writable+, as +attribute+ takes it: { on:, permit: }
      def self.attribute_writable_options(name, writable)
        options = writable_options(name, writable)
        raise ArgumentError, "attribute #{name} can't be writable with policy:; that's for an association" if options&.key?(:policy)

        options
      end

      # +writable+, as +association+ takes it: { on:, policy: }. What the
      # associated records take is up to their own model's Policy, or
      # +policy+ in its place, so it can't take +permit+.
      def self.association_writable_options(name, writable)
        options = writable_options(name, writable)
        if options&.key?(:permit) || writable.is_a?(Array)
          raise ArgumentError, "association #{name} can only be writable: true, false or { on:, policy: }; what can be written of it is up to the associated model's Policy"
        end

        options
      end

      # +association_options+ are each declared association's options,
      # +values+ each attribute's declared +value+, +orderable+ the names of
      # those declared +orderable+, +required+ those of +required_orders+ in
      # order, +filterable_operators+ what's declared +filterable+, as
      # name => :all or the canonical operators it permits, with
      # +filterable_conditions+ those of a standalone +filterable+,
      # +writable_attributes+ what's declared +writable+, as name =>
      # { on:, permit: }, +assigned_attributes+ what's declared with
      # +assign+, as name => { on:, with: }, and +before_writes+ each +before_write+, as
      # { with:, on: }, in order
      attr_reader :conditions, :association_options, :association_conditions, :values, :orderable,
        :required, :filterable_operators, :filterable_conditions, :writable_attributes,
        :assigned_attributes, :before_writes

      def initialize
        @changes = {}
        @conditions = {}
        @values = {}
        @association_options = {}
        @association_conditions = {}
        @orderable = []
        @required = []
        @filterable_operators = {}
        @filterable_conditions = {}
        @writable_attributes = {}
        @assigned_attributes = {}
        @before_writes = []
      end

      # Declare the attribute +name+, changing it with +options+, or add it
      # when +type+ is given and the model doesn't have it. +if+ and +unless+
      # hide it per record, and +value+ renders it in place of the record's.
      # +orderable+ lets a request order by it, and +filterable+ filter on it:
      # +true+ with any operator, or only the operators it lists. +writable+
      # lets a create or update set it, see #writable. It renders whether
      # it's asked for or not; <tt>autoinclude: false</tt> renders it only
      # when the +include+ param asks for it, ie. <tt>include[notes]</tt>.
      def attribute(name, type = nil, **options)
        name = name.to_s
        Builder.autoinclude_option(name, options)
        conditions = options.extract!(:if, :unless)
        value = options.delete(:value)
        orderable!(name, options.delete(:orderable)) if options.key?(:orderable)
        filterable!(name, options.delete(:filterable)) if options.key?(:filterable)
        if options.key?(:writable)
          writable = options.delete(:writable)
          Builder.attribute_writable_options(name, writable)
          writable!(name, writable)
        end
        unknown = options.keys - OPTIONS
        raise ArgumentError, "unknown options for attribute #{name}: #{unknown.join(', ')}" if !unknown.empty?

        changes = (@changes[name] ||= {})
        changes[:type] = type.to_s if type
        changes.merge!(options)
        (@conditions[name] ||= []).concat(conditions.to_a) if !conditions.empty?
        @values[name] = value if value
        self
      end

      def attributes(*names, **options)
        names.each { |name| attribute(name, **options) }
        self
      end

      # Declare the association +name+, so a request may include it and it
      # renders; a method is declared with #computed. +if+ and +unless+ hide
      # it per record. The included records render with +policy+ in place of
      # their own model's Policy, if it's given. Under a polymorphic
      # association there's no single model to check what's included of it
      # against, so +types+ lists the models it can be, ie.
      # `types: [Property, 'Account']`, and what one of their Policies declares
      # can be included of it. +orderable+ lets a request order by what the
      # associated model's own Policy makes orderable, and +filterable+ filter
      # on what it makes filterable. +writable+ lets a create or update write
      # it through nested attributes, see #writable: what's written of the
      # associated records is up to their own model's Policy, or the one
      # <tt>writable: { policy: }</tt> gives. An association that renders with
      # +policy+ has to give one, so writes don't use a Policy by accident.
      # It renders only when the +include+ param asks for it;
      # <tt>autoinclude: true</tt> renders it whether it's asked for or not.
      def association(name, **options)
        name = name.to_s
        Builder.autoinclude_option(name, options)
        if @association_options.dig(name, :computed)
          raise ArgumentError, "#{name} is declared computed, so can't be an association too"
        end
        conditions = options.extract!(:if, :unless)
        orderable!(name, options.delete(:orderable)) if options.key?(:orderable)
        if options.key?(:filterable)
          filterable = options.delete(:filterable)
          if filterable != true && filterable != false
            raise ArgumentError, "association #{name} can only be filterable: true; what can be filtered on it is up to the associated model's Policy"
          end
          filterable!(name, filterable)
        end
        if options.key?(:writable)
          writable = options.delete(:writable)
          Builder.association_writable_options(name, writable)
          writable!(name, writable)
        end
        unknown = options.keys - ASSOCIATION_OPTIONS
        raise ArgumentError, "unknown options for association #{name}: #{unknown.join(', ')}" if !unknown.empty?
        Builder.association_policies_option(name, (@association_options[name] || {}).merge(options))

        (@association_options[name] ||= {}).merge!(options)
        (@association_conditions[name] ||= []).concat(conditions.to_a) if !conditions.empty?
        self
      end

      def associations(*names, **options)
        names.each { |name| association(name, **options) }
        self
      end

      # Declare the methods +names+ of the model, so a request may include
      # them and what they return renders, ie. a value computed on request.
      # A record, or a relation or an Array of records, renders with its
      # Policy, or +policy+, as an association's records do, and +types+ lists
      # the models they can be, to check what's included of them against;
      # plain JSON data renders whole. +if+ and +unless+ hide it per record.
      # It renders only when the +include+ param asks for it;
      # <tt>autoinclude: true</tt> renders it whether it's asked for or not.
      #
      # +params+ lets a request pass params to it, nested in its include under
      # +params+, ie. <tt>include[history][params][status]=inactive</tt> calls
      # <tt>history(status: 'inactive')</tt>. It's what may be sent (see
      # Policy#include_params): an Array, as
      # ActionController::Parameters#permit takes, of the only params it
      # takes, ie. <tt>[:status, { range: [:gt, :lt] }]</tt>, passed as a Hash
      # with Symbol keys; <tt>{}</tt> for any, passed as the
      # ActionController::Parameters sent for the method to permit; or a
      # Symbol naming a method, or a Proc, run on the Policy and given those
      # Parameters, that returns what's passed, or raises
      # StandardAPI::UnpermittedParameters to reject them. It's called without
      # arguments when none are sent.
      #
      # +schema+ describes what it returns, as a JSON Schema, in place of the
      # <tt>{}</tt> schema/read gives it. It's a Hash, or a Symbol naming a
      # method, or a Proc, run on the Policy without a record, that returns
      # one (see Policy#include_schema). It's described as given: a method
      # that can return nil must say so. It doesn't change what renders.
      def computed(*names, **options)
        names.each do |name|
          name = name.to_s
          if @association_options.key?(name) && !@association_options[name][:computed]
            raise ArgumentError, "#{name} is declared an association, so can't be computed too"
          end
          name_options = options.dup
          Builder.autoinclude_option(name, name_options)
          conditions = name_options.extract!(:if, :unless)
          unknown = name_options.keys - COMPUTED_OPTIONS
          raise ArgumentError, "unknown options for computed #{name}: #{unknown.join(', ')}" if !unknown.empty?
          Builder.association_policies_option(name, (@association_options[name] || {}).merge(name_options))
          Builder.association_params_option(name, name_options)
          Builder.computed_schema_option(name, name_options)

          (@association_options[name] ||= { computed: true }).merge!(name_options)
          (@association_conditions[name] ||= []).concat(conditions.to_a) if !conditions.empty?
        end
        self
      end

      # Let a request filter on +names+ without declaring them, ie. a
      # +filter_on+ filter, a has_and_belongs_to_many join table or an
      # association that isn't included, with any operator, or only
      # +operators+. +if+ and +unless+ are decided for the model.
      def filterable(*names, operators: true, **options)
        conditions = options.extract!(:if, :unless)
        raise ArgumentError, "unknown options for filterable: #{options.keys.join(', ')}" if !options.empty?

        names.map(&:to_s).each do |name|
          filterable!(name, operators)
          conditions.empty? ? @filterable_conditions.delete(name) : (@filterable_conditions[name] = conditions.to_a)
        end
        self
      end

      # Order every request by +names+ after what it orders by, ie. +:id+ so
      # pages are stable, unless it already orders by them. They're orderable
      # too, without being declared.
      def required_orders(*names)
        names = names.map(&:to_s)
        @required |= names
        @orderable |= names
        self
      end

      # Let a create or update set +names+ without declaring them, so they
      # aren't rendered, ie. a password or an attr_accessor. What each takes
      # is what its column's type does: a scalar, an array for an array
      # column, or an object or null for a json one, holding any JSON value
      # nested to any depth. +permit+ gives it as strong parameters do
      # instead, ie. <tt>[]</tt> for an array or
      # <tt>[:name, { filter: {} }]</tt> for an array of objects. +on+ is +:create+ or +:update+ to permit it only on
      # one; a model, ie. for the schema, is a create. +if+ and +unless+
      # permit it only when they pass, for the record being written or nil
      # for a model, ie. <tt>writable :roles, if: :admin?</tt>; one that
      # fails leaves it unpermitted, as if it weren't writable. An association
      # is written through nested attributes, as with
      # <tt>association name, writable: true</tt>, so takes +policy+ in place
      # of +permit+.
      def writable(*names, **options)
        options = Builder.writable_options(names.first, options) || {}
        names.map(&:to_s).each { |name| @writable_attributes[name] = options }
        self
      end

      # Set +names+ on a create or update to what +with+ gives, in place of
      # anything the params send, whether or not they're +writable+. +on+ is
      # +:create+ or +:update+ to set them only on one; a new record is a
      # create.
      def assign(*names, **options)
        options = Builder.assign_options(names.first, options)
        names.map(&:to_s).each { |name| @assigned_attributes[name] = options }
        self
      end

      # Adjust or reject the permitted params of a create or update with
      # +method+, a Symbol or a Proc, or the block, after what's +assign+ed is
      # set. +on+ is +:create+ or +:update+ to run it only on one; a new
      # record is a create. They run in the order they're declared.
      def before_write(method = nil, **options, &block)
        @before_writes << Builder.before_write_options(method, block, options)
        self
      end

      # Take back a declaration, ie. one inherited from a parent Policy
      def remove(*names)
        names.map(&:to_s).each do |name|
          @changes.delete(name)
          @conditions.delete(name)
          @values.delete(name)
          @association_options.delete(name)
          @association_conditions.delete(name)
          @orderable.delete(name)
          @required.delete(name)
          @filterable_operators.delete(name)
          @filterable_conditions.delete(name)
          @writable_attributes.delete(name)
          @assigned_attributes.delete(name)
        end
        self
      end

      # New definitions; those in +defaults+ are shared, so aren't changed
      def apply(defaults, model)
        pending = @changes.dup
        definitions = defaults.filter_map do |definition|
          changes = pending.delete(definition[:name])
          writable_definition(definition.merge(changes), changes, model) if changes
        end

        pending.each do |name, changes|
          # A real attribute the query didn't select can't be read from the record
          next if model.attribute_names.include?(name)

          if !changes[:type]
            raise ArgumentError, "#{model.name} has no attribute #{name}; adding one needs a type"
          end
          definitions << writable_definition(DEFAULTS.merge(name: name).merge(changes), changes, model)
        end

        definitions
      end

      # The model's attributes these declarations leave out
      def hidden_attributes(model)
        model.attribute_names - @changes.keys
      end

      # The declared attributes, as name => whether it renders without the
      # +include+ param asking for it (<tt>autoinclude</tt>)
      def attribute_autoincludes
        @changes.to_h { |name, changes| [name, changes[:autoinclude] != false] }
      end

      private

      # A writable attribute can be changed, unless only on create or the
      # model makes it attr_readonly, and a create must set it when it's NOT
      # NULL and not auto populated, unless declared otherwise
      def writable_definition(definition, changes, model)
        writable = @writable_attributes[definition[:name]]
        return definition if !writable

        name = definition[:name]
        definition.merge(
          read_only: changes.fetch(:read_only) { writable[:on] == :create || model.readonly_attribute?(name) },
          required: changes.fetch(:required) do
            definition[:required] ||
              (writable[:on] != :update && definition[:null] == false && !definition[:auto_populated])
          end
        )
      end

      # +writable: false+ takes back an inherited one
      def writable!(name, writable)
        options = Builder.writable_options(name, writable)
        options ? (@writable_attributes[name] = options) : @writable_attributes.delete(name)
      end

      # +orderable: false+ takes back an inherited one, required or not
      def orderable!(name, orderable)
        if orderable
          @orderable |= [name]
        else
          @orderable.delete(name)
          @required.delete(name)
        end
      end

      # +filterable: false+ takes back an inherited one; +true+ or "*" permit
      # any operator
      def filterable!(name, filterable)
        if !filterable
          @filterable_operators.delete(name)
          @filterable_conditions.delete(name)
        elsif filterable == true || filterable.to_s == '*'
          @filterable_operators[name] = :all
        else
          @filterable_operators[name] = Array.wrap(filterable).map { |operator| StandardAPI::Wheres.canonical_operator(operator) }
        end
      end
    end

    class_attribute :policy_steps, instance_accessor: false, default: [].freeze

    class << self
      # See Builder#attribute. Conditions may be a Symbol naming a method or a
      # Proc. Both run on the Policy instance, take no arguments and read the
      # record from +record+, which is nil for a model. So does +value+, which
      # is only run for a record.
      def attribute(name, type = nil, **options)
        validate_attribute(name, options)
        add_step(varies: attribute_varies(options)) { attribute(name, type, **options) }
      end

      def attributes(*names, **options)
        names.each { |name| validate_attribute(name, options) }
        add_step(varies: attribute_varies(options)) { attributes(*names, **options) }
      end

      # See Builder#association. +policy+ is a Policy class, or a Symbol or
      # Proc run like a condition, on the record including them, that returns
      # one, or nil to render the included records with their own Policy. To
      # keep what their own Policy hides, it inherits from it.
      def association(name, **options)
        validate_association(name, options)
        add_step(varies: association_varies(options)) { association(name, **options) }
      end

      def associations(*names, **options)
        names.each { |name| validate_association(name, options) }
        add_step(varies: association_varies(options)) { associations(*names, **options) }
      end

      # See Builder#computed. +policy+ is given as an association's is.
      def computed(*names, **options)
        names.each { |name| validate_included(name, options, 'computed') }
        names.each { |name| Builder.association_params_option(name, options) }
        names.each { |name| Builder.computed_schema_option(name, options) }
        add_step(varies: association_varies(options)) { computed(*names, **options) }
      end

      # See Builder#filterable. It doesn't change what renders, so it can't
      # make the Policy vary by requester.
      def filterable(*names, **options)
        add_step { filterable(*names, **options) }
      end

      # See Builder#required_orders. Like +filterable+, it can't make the
      # Policy vary by requester.
      def required_orders(*names)
        add_step { required_orders(*names) }
      end

      # See Builder#writable. It doesn't change what renders either.
      def writable(*names, **options)
        Builder.writable_options(names.first, options)
        add_step { writable(*names, **options) }
      end

      # See Builder#assign. +with+ is a Symbol naming a method or a Proc, run
      # like a condition, for the record being written. It doesn't change
      # what renders either.
      def assign(*names, **options)
        Builder.assign_options(names.first, options)
        add_step { assign(*names, **options) }
      end

      # See Builder#before_write. It runs like a condition, for the record being
      # written, and is given its permitted params, an
      # ActionController::Parameters it may change in place, or raise for,
      # ie. StandardAPI::UnpermittedParameters. It doesn't change what
      # renders either.
      #
      #   before_write do |params|
      #     params.delete(:caption) if record&.locked?
      #   end
      #   before_write :limit_roles, on: :update
      def before_write(method = nil, **options, &block)
        Builder.before_write_options(method, block, options)
        add_step { before_write(method, **options, &block) }
      end

      def remove(*names)
        add_step { remove(*names) }
      end

      # Declare attributes only known at runtime. +key+ is a Symbol or Proc that
      # reads +record+ (nil for a model), and records with the same result share
      # them: the block runs on the Policy instance once a request per key, is
      # given the key, and declares with +attribute+, +attributes+,
      # +association+, +associations+, +computed+, +filterable+, +required_orders+,
      # +writable+, +assign+, +before_write+ and +remove+.
      # +record+ raises in the block, as the result is shared between records.
      def attributes_for(key, &block)
        raise ArgumentError, 'attributes_for needs a block' if !block

        add_step(key: key, varies: true, &block)
      end

      # Whether the definitions could differ by requester, which fragment
      # caching has to know as its keys can't tell requesters apart. Assumed of
      # conditions, values, attributes_for and an association's +policy+ given
      # as a Symbol or Proc, or one that varies; override to say otherwise.
      #
      # Policies can give each other, or themselves, to an association. One
      # asked again while it's being asked answers false, leaving it to the
      # rest of what the first ask reaches, so they vary if any of them does.
      def varies_by_requester?
        asking = (Thread.current[:standard_api_policy_varies] ||= {}.compare_by_identity)
        return false if asking.key?(self)

        begin
          asking[self] = true
          policy_steps.any? { |step| step[:varies].is_a?(Proc) ? step[:varies].call : step[:varies] }
        ensure
          asking.delete(self)
        end
      end

      private

      # Raises ArgumentError if +options+ aren't ones +attribute+ takes
      def validate_attribute(name, options)
        value = options[:value]
        if value && !value.is_a?(Proc) && !value.is_a?(Symbol)
          raise ArgumentError, "the value of attribute #{name} must be a Symbol or a Proc"
        end
        Builder.attribute_writable_options(name, options[:writable])
        Builder.autoinclude_option(name, options)
      end

      # Whether an attribute declared with +options+ could differ by
      # requester. A value can read the requester as a condition can.
      def attribute_varies(options)
        options.key?(:if) || options.key?(:unless) || !options[:value].nil?
      end

      # Raises ArgumentError if the +policy+, +types+ or +policies+ of
      # +options+, as +association+ or +computed+ (+kind+) takes them, aren't
      # valid
      def validate_included(name, options, kind)
        Builder.autoinclude_option(name, options)
        policy = options[:policy]
        if policy && !policy.is_a?(Proc) && !policy.is_a?(Symbol) && !(policy.is_a?(Class) && policy < StandardAPI::Policy)
          raise ArgumentError, "the policy of #{kind} #{name} must be a subclass of StandardAPI::Policy, a Symbol or a Proc"
        end

        if !Array(options[:types]).all? { |type| type.is_a?(String) || type.is_a?(Class) }
          raise ArgumentError, "the types of #{kind} #{name} must be models or their names"
        end
        Builder.association_policies_option(name, options)
      end

      # Raises ArgumentError if +options+ aren't ones +association+ takes
      def validate_association(name, options)
        policy = options[:policy]
        validate_included(name, options, 'association')
        if options.key?(:schema)
          raise ArgumentError, "association #{name} can't take schema:; it's described from its model"
        end
        if options.key?(:params)
          raise ArgumentError, "association #{name} can't take params:; declare a method that does with computed"
        end

        if options.key?(:filterable) && options[:filterable] != true && options[:filterable] != false
          raise ArgumentError, "association #{name} can only be filterable: true; what can be filtered on it is up to the associated model's Policy"
        end
        writable = Builder.association_writable_options(name, options[:writable])
        if writable && policy && !writable.key?(:policy)
          raise ArgumentError, Policy.writable_policy_message(name)
        end
      end

      # Whether an association declared with +options+ could differ by
      # requester, or a Proc that says, when it's up to the Policy it gives
      def association_varies(options)
        policy = options[:policy]
        varies = options.key?(:if) || options.key?(:unless) || policy.is_a?(Proc) || policy.is_a?(Symbol)
        # What a +params+ Proc gives the method can read the requester too
        varies ||= options[:params].is_a?(Proc) || options[:params].is_a?(Symbol)
        # The Policy it gives can vary too, and may not be fully declared yet
        varies ||= -> { policy.varies_by_requester? } if policy.is_a?(Class)
        varies
      end

      def add_step(key: nil, varies: false, &block)
        self.policy_steps += [{ key: key, varies: varies, block: block }.freeze]
      end
    end

    attr_reader :controller, :model

    def initialize(controller, model)
      @controller = controller
      @model = model
      @builders = {}
      @applied = {}.compare_by_identity
      @failed = {}.compare_by_identity
      @failed_associations = {}.compare_by_identity
    end

    # The definitions to use for +record+, or nil for a model, from
    # +defaults+, the ones Policies#default_definitions builds. What they leave
    # out is hidden_attributes.
    def definitions(defaults, record)
      builder = builder_for(record)
      definitions = (@applied[builder] ||= {}.compare_by_identity)[defaults] ||=
        builder.apply(defaults, model)

      failed = failed_conditions(record)
      definitions = definitions.reject { |definition| failed.include?(definition[:name]) } if !failed.empty?
      record.nil? ? without_failed_writables(builder, definitions) : definitions
    end

    # Names of the attributes +record+ doesn't render for this requester
    def hidden_attributes(record)
      builder_for(record).hidden_attributes(model) + failed_conditions(record)
    end

    # The value of attribute +name+ to render for +record+: its declared
    # +value+, or else the record's own
    def value(record, name)
      value = builder_for(record).values[name.to_s]
      value ? resolve(value, record) : record.public_send(name)
    end

    # Whether +record+, or a model with nil, renders an include of association
    # +name+ for this requester: it's declared and its conditions pass
    def association?(record, name)
      name = name.to_s
      builder_for(record).association_options.key?(name) && !failed_association_conditions(record).include?(name)
    end

    # What a request may include, as name => { policy:, policies:, types:,
    # params:, schema:, autoinclude:, attribute: }: each declared association or
    # computed method, with the Policy class its +policy+ gives for a model
    # (a nil record), every Policy its records can render with (that one,
    # nil being their own, and those +policies+ lists), the models its
    # +types+ name, whether a computed method takes +params+ or has a
    # +schema+, and whether it renders without being asked for (+autoinclude+); and each declared
    # attribute, with +attribute+ true and its +autoinclude+. +if+ and
    # +unless+ don't apply, as they only hide it per record. Raises
    # ArgumentError for an +association+ the model doesn't have, or
    # +computed+ that's one of its associations.
    def declared_includes
      @declared_includes ||= begin
        builder = builder_for(nil)
        includes = builder.association_options.to_h do |name, options|
          check_included_kind(name, options)
          types = Array(options[:types]).map { |type| type.is_a?(String) ? type.constantize : type }
          policy = association_policy(nil, name)
          [name, {
            policy: policy, policies: [policy, *options[:policies]].uniq, types: types,
            params: options.key?(:params), schema: options.key?(:schema), autoinclude: !!options[:autoinclude], attribute: false
          }]
        end
        builder.attribute_autoincludes.each do |name, autoinclude|
          next if includes.key?(name)

          includes[name] = { policy: nil, policies: [nil], types: [], params: false, schema: false, autoinclude: autoinclude, attribute: true }
        end
        includes.with_indifferent_access
      end
    end

    # What the computed method +name+ is called with for +params+, the
    # ActionController::Parameters a request nested in its include under
    # +params+, as its +params+ declares (see Builder#computed): what its
    # permit list permits, the Parameters as sent, or what its Symbol or Proc
    # returns. Raises StandardAPI::UnpermittedParameters for params it
    # doesn't permit, or when it doesn't take +params+.
    def include_params(name, params)
      name = name.to_s
      options = builder_for(nil).association_options[name]
      raise StandardAPI::UnpermittedParameters.new(["#{name}[params]"]) if !options&.key?(:params)

      case permit = options[:params]
      when Proc, Symbol then resolve(permit, nil, params)
      when Hash then params
      else permit_include_params(name, params, permit)
      end
    end

    # The JSON Schema of what the computed method +name+ returns, as its
    # +schema+ declares (see Builder#computed): the Hash, or what its Symbol
    # or Proc returns without a record, with String keys. Nil when it has
    # none.
    def include_schema(name)
      name = name.to_s
      @include_schemas ||= {}
      return @include_schemas[name] if @include_schemas.key?(name)

      schema = builder_for(nil).association_options.dig(name, :schema)
      schema = resolve(schema, nil) if schema.is_a?(Proc) || schema.is_a?(Symbol)
      if !schema.nil? && !schema.is_a?(Hash)
        raise ArgumentError, "the schema of method #{name} must give a Hash"
      end

      @include_schemas[name] = schema&.deep_stringify_keys
    end

    # What a request may order by, for a model (a nil record): the names of
    # the attributes and associations declared +orderable+ whose conditions
    # pass. Ordering through an association is checked against its model's
    # own Policy.
    def permitted_orders
      @permitted_orders ||= builder_for(nil).orderable - failed_conditions(nil) - failed_association_conditions(nil)
    end

    # What every request is ordered by after its own orders, for a model (a
    # nil record): the names declared +required_orders+, in order, unless a
    # condition hides them from the model
    def permitted_required_orders
      @permitted_required_orders ||= builder_for(nil).required - failed_conditions(nil) - failed_association_conditions(nil)
    end

    # What a request may filter on, for a model (a nil record), as name =>
    # :all or the canonical operators it permits: what's declared
    # +filterable+, unless a condition hides it from the model. Filtering
    # through an association is checked against its model's own Policy.
    def permitted_wheres
      @permitted_wheres ||= begin
        builder = builder_for(nil)
        hidden = failed_conditions(nil) + failed_association_conditions(nil) + failed(builder.filterable_conditions, nil)
        builder.filterable_operators.except(*hidden)
      end
    end

    # What a create or update of +record+ may set, a model (nil) being a
    # create: what's declared +writable+, on that action, as name => what it
    # takes, one of
    #
    #   { kind: :scalar }  a single value: a String, Numeric, true, false,
    #                      nil, or another of strong parameters' permitted
    #                      scalars, ie. an uploaded file
    #   { kind: :array }   an array of those, or nil, for an array column
    #   { kind: :json }    an object or nil, holding any JSON value nested to
    #                      any depth, for a json or jsonb column
    #   { kind: :permit, permit: }  what its strong parameters permit, ie.
    #                      <tt>[:name, { filter: {} }]</tt>, gives
    #
    # It's asked before the params are assigned, so the +if+ and +unless+ of
    # the attribute, which decide what renders, don't apply; those of its
    # +writable+ do. Associations are apart (#permitted_associations).
    def writable_attributes(record)
      writable_for(record).each_with_object({}) do |(name, options), writable|
        next if model.reflect_on_association(name)
        if options.key?(:policy)
          raise ArgumentError, "#{name} of #{model.name} isn't an association, so can't be writable with policy:"
        end

        writable[name] = if options.key?(:permit)
          { kind: :permit, permit: options[:permit] }
        elsif model.columns_hash[name]&.array
          { kind: :array }
        elsif json_attribute?(name)
          { kind: :json }
        else
          { kind: :scalar }
        end
      end
    end

    # The names of the associations a create or update of +record+ may write
    # through nested attributes, a model (nil) being a create: those declared
    # +writable+, on that action, or on +on+ when it's given. As with
    # #writable_attributes, only the +if+ and +unless+ of +writable+ apply. What's written of
    # the associated records is up to their own model's Policy.
    def permitted_associations(record, on: nil)
      builder = builder_for(record)
      writable_for(record, on: on).filter_map do |name, options|
        next if !model.reflect_on_association(name)
        if options.key?(:permit)
          raise ArgumentError, "association #{name} of #{model.name} can't be writable with permit:; what can be written of it is up to the associated model's Policy"
        end
        # Declared apart, ie. policy: in one association and writable: in another
        if !builder.association_options.dig(name, :policy).nil? && !options.key?(:policy)
          raise ArgumentError, Policy.writable_policy_message(name, model)
        end

        name
      end
    end

    # What a create or update of +record+ sets, a model (nil) being a
    # create, as name => value: what's declared with +assign+ on that
    # action, each +with+ run for +record+. It overrides the params.
    def assigned_attributes(record)
      assigned_for(record).to_h { |name, options| [name, resolve(options[:with], record)] }
    end

    # The names #assigned_attributes sets for +record+, without running
    # their +with+
    def assigned_attribute_names(record)
      assigned_for(record).keys
    end

    # Run what's declared with +before_write+ on that action for +record+, a model
    # (nil) being a create, on +params+, its permitted params, in order.
    # Returns +params+, which they may have changed.
    def run_before_writes(record, params)
      on = action_for(record)
      builder_for(record).before_writes.each do |before_write|
        resolve(before_write[:with], record, params) if !before_write[:on] || before_write[:on] == on
      end
      params
    end

    # The Policy class the records +record+ writes through the association
    # +name+ are written with in place of their own model's, as
    # <tt>writable: { policy: }</tt> gives it, or nil
    def writable_policy(record, name)
      builder_for(record).writable_attributes.dig(name.to_s, :policy)
    end

    # Why an association that renders with +policy+ needs a writable +policy+
    def self.writable_policy_message(name, model = nil)
      of = model ? " of #{model.name}" : ''
      "association #{name}#{of} renders with policy:, so say which Policy writes it with writable: { policy: }, ie. its own model's or the same one"
    end

    # The Policy class the records +record+ includes through the association
    # +name+ render with in place of their own model's, or nil. A Proc or
    # method +policy+ gives it per record, and what's included of the records
    # was checked against the Policies it can give (#declared_includes), so
    # it raises ArgumentError for one it gives that isn't among them.
    def association_policy(record, name)
      policy = builder_for(record).association_options.dig(name.to_s, :policy)
      return policy if !policy.is_a?(Proc) && !policy.is_a?(Symbol)

      given = resolve(policy, record)
      if record && (declared = declared_includes[name]) && !declared[:policies].include?(given)
        raise ArgumentError, "the policy: of association #{name} of #{model.name} gave #{given&.name || 'nil'} for a record, " \
          "but for a model #{declared[:policy]&.name || 'nil'}; list the others it gives with policies:"
      end
      given
    end

    # Run the block with +record+ as its record, as a declaration's block is.
    # Policy::Record calls the Policy's own methods in it.
    def with_record(record)
      previous, @record = @record, record
      yield
    ensure
      @record = previous
    end

    private

    # The record a condition or attributes_for key is being run for, or nil for
    # a model
    def record
      raise ArgumentError, 'record is shared between records in an attributes_for block; use the key it is given' if @declarations

      @record
    end

    def method_missing(name, ...)
      controller.send(name, ...)
    end

    def respond_to_missing?(name, include_private = false)
      controller.respond_to?(name, true) || super
    end

    def attribute(name, type = nil, **options)
      declarations.attribute(name, type, **options)
    end

    def attributes(*names, **options)
      declarations.attributes(*names, **options)
    end

    def association(name, **options)
      declarations.association(name, **options)
    end

    def associations(*names, **options)
      declarations.associations(*names, **options)
    end

    def computed(*names, **options)
      declarations.computed(*names, **options)
    end

    def filterable(*names, **options)
      declarations.filterable(*names, **options)
    end

    def required_orders(*names)
      declarations.required_orders(*names)
    end

    def writable(*names, **options)
      declarations.writable(*names, **options)
    end

    def assign(*names, **options)
      declarations.assign(*names, **options)
    end

    def before_write(method = nil, **options, &block)
      declarations.before_write(method, **options, &block)
    end

    def remove(*names)
      declarations.remove(*names)
    end

    def declarations
      @declarations || raise(ArgumentError, 'declare attributes in the class body or an attributes_for block')
    end

    # What's declared +writable+ for +record+, less what's only writable on
    # the other action
    def writable_for(record, on: nil)
      on ||= action_for(record)
      builder_for(record).writable_attributes.reject do |_, options|
        (options[:on] && options[:on] != on) || writable_condition_failed?(options, record)
      end
    end

    # Whether the writable +if+ or +unless+ in +options+ fails for +record+
    def writable_condition_failed?(options, record)
      options.slice(:if, :unless).any? { |kind, condition| !!resolve(condition, record) == (kind == :unless) }
    end

    # What's declared with +assign+ for +record+, less what's only assigned
    # on the other action. Raises ArgumentError for a name the model can't
    # set, or one it makes attr_readonly that isn't only assigned on create.
    def assigned_for(record)
      on = action_for(record)
      builder_for(record).assigned_attributes.reject do |name, options|
        if !model.attribute_names.include?(name) && !model.method_defined?("#{name}=")
          raise ArgumentError, "#{model.name} has no attribute #{name} to assign"
        end
        if options[:on] != :create && model.readonly_attribute?(name)
          raise ArgumentError, "#{name} of #{model.name} is attr_readonly, so can only be assigned on: :create"
        end

        options[:on] && options[:on] != on
      end
    end

    # +definitions+ of a model, with those whose writable +if+ or +unless+
    # fails for it read only and not required. A record's aren't changed, so
    # rendering one doesn't run them.
    def without_failed_writables(builder, definitions)
      failed = builder.writable_attributes.filter_map do |name, options|
        name if writable_condition_failed?(options, nil)
      end
      return definitions if failed.empty?

      definitions.map do |definition|
        failed.include?(definition[:name]) ? definition.merge(read_only: true, required: false) : definition
      end
    end

    def json_attribute?(name)
      [:json, :jsonb].include?(model.type_for_attribute(name).type)
    end

    def action_for(record)
      record.nil? || record.new_record? ? :create : :update
    end

    def failed_conditions(record)
      @failed[record] ||= failed(builder_for(record).conditions, record)
    end

    def failed_association_conditions(record)
      @failed_associations[record] ||= failed(builder_for(record).association_conditions, record)
    end

    def failed(conditions, record)
      conditions.filter_map do |name, list|
        name if list.any? { |kind, condition| !!resolve(condition, record) == (kind == :unless) }
      end
    end

    def builder_for(record)
      steps = self.class.policy_steps
      keys = steps.map { |step| resolve(step[:key], record) if step[:key] }

      @builders[keys] ||= begin
        @declarations = Builder.new
        steps.zip(keys) { |step, key| instance_exec(key, &step[:block]) }
        @declarations
      ensure
        @declarations = nil
      end
    end

    # Raises ArgumentError if +name+, declared with +options+, is declared
    # +association+ but isn't one of the model's associations, or +computed+
    # but is one. Without a model, ie. a Policy +policy+ gives the records of
    # a polymorphic association, there's nothing to check it against.
    def check_included_kind(name, options)
      return if !model.respond_to?(:reflect_on_association)

      association = model.reflect_on_association(name)
      if options[:computed] && association
        raise ArgumentError, "#{name} of #{model.name} is an association, so is declared with association, not computed"
      elsif !options[:computed] && !association
        raise ArgumentError, "#{name} of #{model.name} isn't an association; declare a method with computed"
      end
    end

    # +params+ as +permit+, a strong parameters permit list, permits them, or
    # raises StandardAPI::UnpermittedParameters naming each it doesn't, ie.
    # <tt>history[params][range][eq]</tt>
    def permit_include_params(name, params, permit)
      permitted = begin
        params.permit(*permit)
      rescue ActionController::UnpermittedParameters => e
        # Under action_on_unpermitted_parameters = :raise
        raise StandardAPI::UnpermittedParameters.new(e.params.map { |param| "#{name}[params][#{param}]" })
      end

      unpermitted = unpermitted_include_params(params.to_unsafe_h, permitted.to_h, "#{name}[params]")
      raise StandardAPI::UnpermittedParameters.new(unpermitted) if !unpermitted.empty?

      permitted
    end

    # The paths of what's in +sent+ that +kept+, what was permitted of it,
    # doesn't have, under +path+
    def unpermitted_include_params(sent, kept, path)
      sent.flat_map do |key, value|
        sub_path = "#{path}[#{key}]"
        if !kept.key?(key)
          [sub_path]
        elsif value.is_a?(Hash) && kept[key].is_a?(Hash)
          unpermitted_include_params(value, kept[key], sub_path)
        elsif value != kept[key]
          [sub_path]
        else
          []
        end
      end
    end

    def resolve(callable, record, *args)
      with_record(record) do
        callable.is_a?(Proc) ? instance_exec(*args, &callable) : send(callable, *args)
      end
    end

  end
end

require 'standard_api/policy/record'
