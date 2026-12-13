module StandardAPI
  module Controller
    include StandardAPI::Orders
    include StandardAPI::Includes
    include StandardAPI::Wheres

    # Keys that may appear alongside association names in an `include` and that
    # scope the query rather than name a relation.
    RESERVED_INCLUDE_KEYS = ['limit', 'offset', 'order', 'when', 'where', 'distinct', 'distinct_on', 'params'].freeze

    delegate :preloadables, :model_partial,
      :read_schema_for, :write_schema_for, :query_schema_for, to: :helpers

    def self.included(klass)
      klass.include StandardAPI::Policies
      klass.helper_method :includes, :record_policy, :rendering_policy, :policy_varies?,
        :masked?, :mask_affect?, :orders, :model, :models, :resource_limit,
        :default_limit, :mask
      klass.before_action :set_standardapi_headers
      klass.before_action :includes, only: [:create, :update, :create_resource]

      klass.rescue_from StandardAPI::ParameterMissing, with: :bad_request
      klass.rescue_from StandardAPI::UnpermittedParameters, with: :bad_request
      klass.rescue_from ::ActiveRecord::InvalidSort, with: :bad_request
      klass.rescue_from ::ActiveRecord::InvalidFilter, with: :bad_request
      klass.append_view_path(File.join(File.dirname(__FILE__), 'views'))
      klass.extend(ClassMethods)
    end

    def tables
      Rails.application.eager_load! if !Rails.application.config.eager_load

      tables = ApplicationController.descendants
      tables.select! { |c| c.ancestors.include?(self.class) && c != self.class }
      tables.map!(&:model).compact!
      tables.map!(&:table_name)
      render json: tables
    end

    if Rails.env == 'development'
      def schema
        Rails.application.eager_load! if !Rails.application.config.eager_load
      end
    end

    # JSON Schema of the record #show renders, with the +include+ param. Not
    # found for a controller without a model, which has nothing to describe.
    def read_schema
      return head :not_found if model.nil?

      render json: read_schema_for(model, includes)
    end

    # JSON Schema of the params #create and #update accept
    def write_schema
      return head :not_found if model.nil?

      render json: write_schema_for(model)
    end

    # JSON Schema of the params #index and #calculate accept
    def query_schema
      return head :not_found if model.nil?

      render json: query_schema_for(model)
    end

    def index
      records = preloadables(resources.limit(limit).offset(params[:offset]).sort(orders), includes)
      instance_variable_set("@#{model.model_name.plural}", records)
    end

    def calculate
      @calculations = resources.reorder(nil).pluck(*calculate_selects).map do |c|
        if c.is_a?(Array)
          c.map { |v| v.is_a?(BigDecimal) ? v.to_f : v }
        else
          c.is_a?(BigDecimal) ? c.to_f : c
        end
      end
      @calculations = Hash[@calculations] if @calculations[0].is_a?(Array) && group_by.any?

      render json: @calculations
    end

    def show
      instance_variable_set("@#{model.model_name.singular}", resource)
    end

    def new
      instance_variable_set("@#{model.model_name.singular}", model.new) if model
    end

    def create
      resource.assign_attributes(model_params)
      instance_variable_set("@#{model.model_name.singular}", resource)

      if resource.save
        headers['Affected-Rows'] = 1
        if request.format == :html
          redirect_to url_for(
            controller: resource.class.base_class.model_name.collection,
            action: 'show',
            id: resource.id,
            only_path: true
          )
        else
          render :show, status: :created
        end
      else
        headers['Affected-Rows'] = 0
        if request.format == :html
          render :new, status: :bad_request
        else
          render :show, status: :bad_request
        end
      end
    end

    def update
      instance_variable_set("@#{model.model_name.singular}", resource)

      if resource.update(model_params)
        headers['Affected-Rows'] = 1
        if request.format == :html
          redirect_to url_for(
            controller: resource.class.base_class.model_name.collection,
            action: 'show',
            id: resource.id,
            only_path: true
          )
        else
          render :show, status: :ok
        end
      else
        headers['Affected-Rows'] = 0
        if request.format == :html
          render :edit, status: :bad_request
        else
          render :show, status: :bad_request
        end
      end
    end

    def destroy
      records = resources.find(params[:id].split(','))
      model.transaction { records.each(&:destroy!) }

      headers['Affected-Rows'] = records.size
      head :no_content
    end

    def remove_resource
      resource = resources.find(params[:id])
      association = writable_relationship(resource)
      # Only a record of the collection can be removed from it
      scope = association.collection? ? association.scope : association.klass
      subresource = nested_scope(association.klass, scope).find(params[:resource_id])

      result = case association
      when ::ActiveRecord::Associations::CollectionAssociation
        association.delete(subresource)
      when ::ActiveRecord::Associations::SingularAssociation
        if association.reader&.id == subresource.id
          resource.update(association.reflection.name => nil)
        end
      end
      head result ? :no_content : :not_found
    end

    def add_resource
      resource = resources.find(params[:id])
      association = writable_relationship(resource)
      subresource = nested_scope(association.klass).find(params[:resource_id])

      result = case association
      when ::ActiveRecord::Associations::CollectionAssociation
        association.concat(subresource)
      when ::ActiveRecord::Associations::SingularAssociation
        resource.update(association.reflection.name => subresource)
      end
      head result ? :created : :bad_request
    rescue ::ActiveRecord::RecordNotUnique
      render json: {errors: [
        "Relationship between #{resource.class.name} and #{subresource.class.name} violates unique constraints"
      ]}, status: :bad_request
    end

    def create_resource
      resource = resources.find(params[:id])
      association = writable_relationship(resource)
      name = association.reflection.name
      parent_policy = record_policy(resource)
      subresource = association.klass.new
      subresource.assign_attributes(filter_model_params(subresource, params[model_name(association.klass)],
        policy: parent_policy.writable_policy(name)))

      result = case association
      when ::ActiveRecord::Associations::CollectionAssociation
        association.concat(subresource)
      when ::ActiveRecord::Associations::SingularAssociation
        resource.update(name => subresource)
      end

      partial = model_partial(subresource)
      partial_record_name = partial.split('/').last.to_sym
      # Rendered as an include of it would be
      locals = { partial_record_name => subresource, policy: parent_policy.association_policy(name) }
      render partial: partial, locals: locals, status: result ? :created : :bad_request
    end

    def mask
      @mask ||= Hash.new do |hash, key|
        hash[key] = mask_for(key)
      end
    end

    # Override if you want to support masking
    def mask_for(table_name)
      # case table_name
      # when 'accounts'
      # end
    end

    # The key +model+'s params are sent under, and its Policy is registered
    # under
    def model_name(model)
      if model.model_name.singular.starts_with?('habtm_')
        model.reflect_on_all_associations.map { |a| a.klass.base_class.model_name.singular }.sort.join('_')
      else
        model.model_name.singular
      end
    end

    module ClassMethods

      def model
        return @model if defined?(@model)
        @model = name.sub(/Controller\z/, '').singularize.camelize.safe_constantize
      end

    end

    private

    def bad_request(exception)
      render body: exception.to_s, status: :bad_request
    end

    def set_standardapi_headers
      headers['StandardAPI-Version'] = StandardAPI::VERSION
    end

    def model
      if action_name&.end_with?('_resource')
        relationship.klass
      else
        self.class.model
      end
    end

    # The reflection of the association the relationship routes name. A
    # polymorphic one has no single model to find the record in or mask.
    def relationship
      reflection = self.class.model.reflect_on_association(params[:relationship].to_s)
      if !reflection || reflection.polymorphic?
        raise StandardAPI::UnpermittedParameters.new([params[:relationship].to_s])
      end

      reflection
    end

    # The association of +resource+ the relationship routes write, which its
    # Policy has to make writable, as for a nested write of it on update
    def writable_relationship(resource)
      name = relationship.name.to_s
      if !record_policy(resource).writable_associations.include?(name)
        raise StandardAPI::UnpermittedParameters.new([name])
      end

      resource.association(name)
    end

    def models
      return @models if defined?(@models)
      Rails.application.eager_load! if !Rails.application.config.eager_load

      @models = ApplicationController.descendants
      @models.select! { |c| c.ancestors.include?(self.class) && c != self.class }
      @models.map!(&:model).compact!
      # Several controllers can serve one model; schema.json lists it once.
      @models.uniq!
      @models
    end

    def model_params
      return @model_params if instance_variable_defined?(:@model_params)
      @model_params = filter_model_params(resource, params[model_name(model)])
    end

    # The params of +resource+ its Policy, or +policy+ in its place, makes
    # writable, each kept when it's what the Policy says it takes
    # (Policy::Record#writable_attributes, #writable_param?), and of the
    # associations it makes writable (Policy::Record#writable_associations):
    # the nested records' own, their ids, or the foreign key. Anything else
    # sent is refused with a 400, or dropped, per
    # StandardAPI.action_on_unpermitted_parameters (#unpermitted_parameters!). What it
    # assigns (Policy::Record#assigned_attributes) overrides the params, and
    # then its before_writes run on them (Policy::Record#run_before_writes).
    def filter_model_params(resource, model_params, allow_id: nil, policy: nil)
      write_policy = record_policy(resource, policy)
      if !model_params
        params = write_policy.run_before_writes(ActionController::Parameters.new(write_policy.assigned_attributes))
        # The server set all of it, so it's permitted
        return params.empty? ? params : params.permit!
      end

      writable = write_policy.writable_attributes
      # A nested record's id says which record to update
      writable = { 'id' => { kind: :scalar } }.merge(writable) if allow_id
      permitted_params = ActionController::Parameters.new
      dropped = []
      writable.each do |name, takes|
        if takes[:kind] == :permit && model_params.has_key?(name) && model_params[name].nil?
          # null clears it, as for any other column; strong parameters drop it
          permitted_params[name] = nil
        elsif takes[:kind] == :permit
          # Strong parameters apply the shape it's declared with, and what
          # they leave out of what's sent is dropped
          begin
            kept = model_params.slice(name).permit(name => takes[:permit])
            permitted_params.merge!(kept)
            dropped.concat(unpermitted_param_keys(model_params[name], kept[name], name)) if model_params.has_key?(name)
          rescue ActionController::UnpermittedParameters
            dropped << name
          end
        else
          keys = [name]
          # A multiparameter attribute, ie. a date sent as name(1i), name(2i)
          keys.concat(model_params.keys.grep(/\A#{Regexp.escape(name)}\(\d+[if]?\)\z/)) if takes[:kind] == :scalar
          keys.each do |key|
            permitted_params[key] = model_params[key] if model_params.has_key?(key) && writable_param?(takes[:kind], model_params[key])
          end
        end
      end

      nested_keys = []
      write_policy.writable_associations.each do |relation|
        association = resource.association(relation.to_sym)
        attributes_key = association.reflection.name.to_s
        nested_policy = write_policy.writable_policy(relation)
        ids_key = "#{association.reflection.name.to_s.singularize}_ids"
        nested_keys << attributes_key
        nested_keys << ids_key if association.collection?
        # Only a belongs_to's foreign key is the record's own column
        nested_keys.concat(Array(association.reflection.foreign_key).map(&:to_s)) if association.reflection.belongs_to?
        nested_keys << association.reflection.foreign_type.to_s if association.reflection.polymorphic?
        if model_params.has_key?(attributes_key)
          nested = model_params[attributes_key]
          permitted_params[attributes_key] = if nested.nil?
            nil
          elsif nested.is_a?(Array)
            ids = nested.filter_map { |entry| entry['id'] }
            found = ids.empty? ? [] : nested_scope(association.klass).find(ids)
            nested.map do |entry|
              nested_record = entry['id'] ? found.find { |record| record.id.to_s == entry['id'].to_s } : association.klass.new
              write_nested_record(nested_record, entry, nested_policy)
            end
          else
            nested_record = nested['id'] ? nested_scope(association.klass).find(nested['id']) : association.klass.new
            write_nested_record(nested_record, nested, nested_policy)
          end
        elsif association.collection? && model_params.has_key?(ids_key)
          if writable_param?(:array, model_params[ids_key])
            # Rails' photo_ids= would find them unscoped
            records = nested_scope(association.klass).find(Array(model_params[ids_key]))
            permitted_params[attributes_key] = records.map do |record|
              write_nested_record(record, ActionController::Parameters.new('id' => record.id), nested_policy)
            end
          else
            nested_keys.delete(ids_key)
          end
        elsif association.reflection.belongs_to? && model_params.has_key?(association.reflection.foreign_key)
          permitted_params[association.reflection.foreign_key] = model_params[association.reflection.foreign_key]
          permitted_params[association.reflection.foreign_type] = model_params[association.reflection.foreign_type] if association.reflection.polymorphic?
        end
      end
      dropped = (model_params.keys - permitted_params.keys - nested_keys) + dropped
      unpermitted_parameters!(dropped)

      # What's kept was checked above, and the nested records were filtered by
      # their own Policy
      permitted_params.permit!

      write_policy.assigned_attributes.each { |name, value| permitted_params[name] = value }
      write_policy.run_before_writes(permitted_params)
    end

    # The records of +klass+, in +scope+, a nested id or a relationship route
    # can name: those #mask lets the requester see, so one it hides is a 404
    # as in #resources
    def nested_scope(klass, scope = klass)
      scope.filter(mask[klass.table_name.to_sym])
    end

    # Assign +record+, a nested record, what its Policy, or +policy+ in its
    # place, permits of +params+. One sent with only its id still runs it.
    def write_nested_record(record, params, policy)
      record.assign_attributes(filter_model_params(record, params, allow_id: true, policy: policy))
      record
    end

    # Refuses +keys+, the params a write sent that its Policy doesn't let
    # through, with a 400 (StandardAPI::UnpermittedParameters), or logs them as
    # strong parameters do, or neither, per
    # StandardAPI.action_on_unpermitted_parameters.
    def unpermitted_parameters!(keys)
      return if keys.empty?

      case StandardAPI.action_on_unpermitted_parameters
      when :raise
        raise StandardAPI::UnpermittedParameters.new(keys)
      when :log
        ActiveSupport::Notifications.instrument('unpermitted_parameters.action_controller', keys: keys,
          context: { controller: self.class.name, action: action_name, request: request, params: request&.filtered_parameters })
      end
    end

    # The keys of +sent+, a param, that +kept+, what a strong parameters
    # permit kept of it, left out, named from +name+ as in name[key].
    def unpermitted_param_keys(sent, kept, name)
      case sent
      when ActionController::Parameters, Hash
        return [name] if !kept.is_a?(ActionController::Parameters) && !kept.is_a?(Hash)
        sent.keys.flat_map do |key|
          kept.has_key?(key) ? unpermitted_param_keys(sent[key], kept[key], "#{name}[#{key}]") : ["#{name}[#{key}]"]
        end
      when Array
        return [name] if !kept.is_a?(Array) || kept.size != sent.size
        sent.zip(kept).flat_map { |s, k| unpermitted_param_keys(s, k, "#{name}[]") }.uniq
      else
        kept.nil? && !sent.nil? ? [name] : []
      end
    end

    # Whether +value+, a param, is what an attribute of +kind+ takes
    # (Policy#writable_attributes). A scalar is what strong parameters permit
    # as one (ActionController::Parameters::PERMITTED_SCALAR_TYPES): a
    # String, Symbol, Numeric, true, false, nil, Date, Time, or an uploaded
    # file or IO; so a Hash or an Array sent to a scalar column is dropped, as
    # strong parameters drop it. An array column takes an Array of scalars,
    # or nil. A json column takes an object or nil, its values any JSON value:
    # a scalar, or a Hash or an Array of them nested to any depth.
    def writable_param?(kind, value)
      case kind
      when :scalar then permitted_scalar_param?(value)
      when :array then value.nil? || (value.is_a?(Array) && value.all? { |v| permitted_scalar_param?(v) })
      when :json then value.nil? || ((value.is_a?(Hash) || value.is_a?(ActionController::Parameters)) && json_param?(value))
      else false
      end
    end

    def json_param?(value)
      case value
      when ActionController::Parameters, Hash then value.each_value.all? { |v| json_param?(v) }
      when Array then value.all? { |v| json_param?(v) }
      else permitted_scalar_param?(value)
      end
    end

    def permitted_scalar_param?(value)
      ActionController::Parameters::PERMITTED_SCALAR_TYPES.any? { |type| value.is_a?(type) }
    end

    # True when what +klass+ renders could differ by requester: its Policy
    # could (Policy.varies_by_requester?), or that of any model +includes+
    # reach through it. A record loaded as +klass+ can be of one of its STI
    # subclasses, which renders with its own Policy, so theirs count as well
    # (#rendered_models).
    #
    # This is deliberately a "could apply" test rather than "does apply": it
    # answers the question without a record in hand, which is what the view
    # caching guards need. Policies#record_policy is resolved per record and
    # may depend on the current user, but the fragment cache keys in the views
    # are built from record timestamps only. Caching a fragment whose contents
    # depend on the requester would let one requester's response be served to
    # another, so the views use this to skip caching whenever it could.
    def policy_varies?(klass, includes = {})
      @policy_varies ||= {}
      varies = @policy_varies.fetch(klass) do
        @policy_varies[klass] = rendered_models(klass).any? { |k| model_policy(k)&.class&.varies_by_requester? }
      end
      return true if varies

      includes.any? do |inc, subinc|
        next false if RESERVED_INCLUDE_KEYS.include?(inc.to_s)

        association = klass.reflect_on_association(inc)
        # A method can return records of any model, which render with their
        # Policy and, for a relation, through #mask, so assume it could vary.
        next true if association.nil?
        # A polymorphic association's class isn't known until a record is
        # loaded, so assume it could vary.
        next true if association.polymorphic?

        policy_varies?(association.klass, subinc.is_a?(Hash) ? subinc : {})
      end
    end

    # The models a record loaded as +klass+ could turn out to be: +klass+ and,
    # with single table inheritance, its subclasses. Which one isn't known
    # until the record is loaded, and a cached fragment never loads it.
    #
    # A subclass is only known once it's loaded, so without eager loading
    # (ie. in development) the app is loaded first, as #models does.
    # Otherwise a fragment rendered before the subclass was first referenced
    # would be cached as though its Policy didn't exist.
    def rendered_models(klass)
      sti = klass.respond_to?(:inheritance_column) && klass.inheritance_column &&
        klass.columns_hash.key?(klass.inheritance_column.to_s)
      return [klass] if !sti

      Rails.application.eager_load! if !Rails.application.config.eager_load
      [klass, *klass.descendants]
    end

    # True when #mask hides rows of +klass+ for this request.
    def masked?(klass)
      mask[klass.table_name.to_sym].present?
    end

    # True when rendering +klass+ with +includes+ depends on the current mask.
    #
    # _record filters every included collection through #mask, so which rows
    # appear inside a fragment varies by requester while the cache key does
    # not. Same problem as #policy_varies?, same fix: don't cache it. The
    # top level is masked in #resources rather than in the view, so a record
    # the mask hides is simply absent from the collection and needs no guard
    # here.
    def mask_affect?(klass, includes)
      includes.any? do |inc, subinc|
        next false if RESERVED_INCLUDE_KEYS.include?(inc.to_s)

        association = klass.reflect_on_association(inc)
        next false if association.nil?
        next true if association.polymorphic?
        next true if association.collection? && masked?(association.klass)

        mask_affect?(association.klass, subinc.is_a?(Hash) ? subinc : {})
      end
    end

    def resources
      query = self.class.model.filter(wheres).filter(mask[self.class.model.table_name.to_sym])

      if params[:distinct_on]
        query = query.distinct_on(params[:distinct_on])
      elsif params[:distinct]
        query = query.distinct
      end

      if params[:join]
        query = query.joins(params[:join].to_sym)
      end

      query = query.group(*group_by) if group_by.any?

      query
    end

    def resource
      return @resource if instance_variable_defined?(:@resource)

      @resource = if action_name == "create"
        model.new
      else
        preloadables(resources, includes).find(params[:id])
      end
    end

    # The associations +attributes+ write through nested attributes, as
    # includes, so #create and #update render what they wrote. +on+ is the
    # action writing them, as the record itself isn't loaded yet, and
    # +policy+ the Policy class they're written with, if not their own.
    def nested_includes(model, attributes, on, policy = nil)
      write_policy = record_policy(model, policy)
      writable = write_policy.writable_associations(on: on)
      includes = {}
      attributes&.each do |key, value|
        association = model.reflect_on_association(key)
        if association && writable.include?(association.name.to_s)
          includes[key] = if value.is_a?(Hash)
            nested_includes(association.klass, value, value['id'] ? :update : :create, write_policy.writable_policy(association.name))
          else
            {}
          end
        end
      end

      includes
    end

    def includes
      # Sanitized whether it's sent or not, for what the Policies autoinclude
      @includes ||= sanitize_includes(params[:include], model)

      # What a create or update wrote through nested attributes renders too,
      # where the Policy declares it
      if (action_name == 'create' || action_name == 'update') && model && params.has_key?(model.model_name.singular)
        @includes.reverse_merge!(nested_includes(model, params[model.model_name.singular].to_unsafe_h, action_name.to_sym))
      end

      @includes
    end

    def default_orders
      nil
    end

    # The +where+ param, checked against what the Policy makes filterable. It filters
    # #resources, ie. the controller's model even in the *_resource actions,
    # where #model is the association's model.
    def wheres
      return @wheres if defined?(@wheres)

      @wheres = sanitize_wheres(params['where'], record_policy(self.class.model))
    end

    # The +group_by+ param as columns of the controller's model, which
    # #resources groups by and #calculate selects. Only column names are
    # accepted; a String passed to +group+ would be used as raw SQL. Each
    # must be one the Policy makes filterable: grouping and counting shows
    # no more than filtering on each value and counting does.
    def group_by
      return @group_by if defined?(@group_by)

      model = self.class.model
      filterable = record_policy(model).filterable
      @group_by = Array.wrap(params[:group_by]).map do |name|
        if !name.is_a?(String) || !model.columns_hash.has_key?(name) || !filterable.has_key?(name)
          raise StandardAPI::UnpermittedParameters.new(["group_by"])
        end

        self.class.model.arel_table[name]
      end
    end

    # The +order+ param, or #default_orders without one, checked against what
    # the Policy makes orderable, then what it declares +required_orders+ that
    # isn't already ordered by
    def orders
      return @orders if defined?(@orders)

      policy = record_policy(model)
      orders = sanitize_orders(params[:order] || default_orders, policy)
      ordered = order_names(orders)
      required = policy.required_orders.reject { |name| ordered.include?(name) }
      @orders = required.empty? ? orders : Array.wrap(orders) + required
    end

    # The maximum number of results returned by #index
    def resource_limit
      1000
    end

    # The default limit if params[:limit] is no specified in a request.
    # If this value should be less than the `resource_limit`. Return `nil` if
    # you want the limit param to be required.
    def default_limit
      nil
    end

    def limit
      if resource_limit
        limit = limit_param&.to_i || default_limit

        if !limit
          raise StandardAPI::ParameterMissing.new(:limit)
        elsif limit > resource_limit
          raise StandardAPI::UnpermittedParameters.new([:limit, limit])
        end

        limit
      else
        limit_param
      end
    end

    def limit_param
      limit = params[:limit]
      raise StandardAPI::UnpermittedParameters.new([:limit]) if !limit.nil? && !limit.is_a?(String) && !limit.is_a?(Integer)
      limit
    end

    CALCULATE_FUNCTIONS = %w(minimum maximum average sum count).freeze

    # The +select+ param of #calculate, ie.
    #
    #   [{ count: '*' }]
    #   [{ count: '*', maximum: 'id' }, { sum: { distinct: 'size' } }]
    #   [{ sum: 'accounts.photos_count' }] # with join: 'accounts'
    #
    # A column is aggregated only if the Policy makes it filterable, as range
    # filters and counts already disclose its values. "association.column"
    # needs the association filterable and joined by +join+, and the column
    # filterable in the associated model's Policy. Anything else raises
    # StandardAPI::UnpermittedParameters.
    def calculate_selects
      return @selects if defined?(@selects)

      selects = params[:select]
      selects = [selects] if !selects.is_a?(Array)

      @selects = group_by.dup
      selects.each do |select|
        next if select.nil?
        raise StandardAPI::UnpermittedParameters.new(['select']) if !select.is_a?(ActionController::Parameters)

        select.each_pair do |func, value|
          func = func.to_s
          raise StandardAPI::UnpermittedParameters.new(["select[#{func}]"]) if !CALCULATE_FUNCTIONS.include?(func)

          distinct = value.is_a?(ActionController::Parameters)
          column = distinct && value.keys == ['distinct'] ? value[:distinct] : value
          raise StandardAPI::UnpermittedParameters.new(["select[#{func}]"]) if !column.is_a?(String)

          attribute = if column == '*' && func == 'count' && !distinct
            Arel.star
          else
            calculate_attribute(column) || raise(StandardAPI::UnpermittedParameters.new(["select[#{func}]"]))
          end

          node = attribute.send(func)
          node.distinct = distinct
          @selects << node
        end
      end

      @selects
    end

    # The Arel attribute for +column+ of a #calculate select, or nil if the
    # Policies don't permit it
    def calculate_attribute(column)
      model = self.class.model
      parts = column.split('.', -1)

      if parts.length == 2
        association = calculate_join(parts[0])
        return if !association

        model = association.klass
      elsif parts.length != 1
        return
      end

      name = parts.last
      return if !model.columns_hash.has_key?(name) || !record_policy(model).filterable.has_key?(name)

      model.arel_table[name]
    end

    # The association +name+ if its Policy makes it filterable and +join+
    # joins it under its own table name, so "table.column" refers to it
    def calculate_join(name)
      model = self.class.model
      return if params[:join] != name || !record_policy(model).filterable.has_key?(name)

      association = model.reflect_on_association(name)
      return if !association || association.polymorphic?

      # A table joined twice is aliased, so its name would be ambiguous
      tables = [model.table_name] + association.chain.map(&:table_name)
      association if tables.uniq.size == tables.size
    end

  end
end
