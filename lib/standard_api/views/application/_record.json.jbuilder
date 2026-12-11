policy = record_policy(record, local_assigns[:policy])
policy.rendered_attributes(includes).each do |definition|
  serialize_attribute(json, record, definition[:name], definition[:type]&.to_sym)
end

policy.includes(includes).each do |name, sub_include, sub_policy|
  case association = record.class.reflect_on_association(name)
  when ::ActiveRecord::Reflection::AbstractReflection
    if association.collection?
      can_cache = can_cache_relation?(record, name, sub_include, sub_policy)
      json.set! name do
        json.cache_if!(can_cache, can_cache ? association_cache_key(record, name, sub_include) : nil) do
          partial = model_partial(association.klass)

          # TODO limit causes preloaded assocations to reload
          sub_records = record.public_send(name)

          # Apply the controller's mask for the included association's table, so
          # row-level scoping (e.g. hiding restricted rows) is enforced on
          # includes the same as on the top-level resource.
          if respond_to?(:mask)
            sub_records = sub_records.filter(mask[association.klass.table_name.to_sym])
          end

          sub_records = sub_records.limit(sub_include['limit']) if sub_include['limit']
          sub_records = sub_records.offset(sub_include['offset']) if sub_include['offset']
          sub_records = sub_records.resort(sub_include['order']) if sub_include['order']
          sub_records = sub_records.filter(sub_include['where']) if sub_include['where']
          sub_records = sub_records.distinct if sub_include['distinct']
          sub_records = sub_records.distinct_on(sub_include['distinct_on']) if sub_include['distinct_on']

          json.array! sub_records, partial: partial, as: partial.split('/').last, locals: { includes: sub_include, policy: sub_policy }
        end
      end
    else
      can_cache = can_cache_relation?(record, name, sub_include, sub_policy)
      cache_key = nil

      if can_cache
        if association.is_a?(::ActiveRecord::Reflection::BelongsToReflection)
          can_cache = can_cache && !record.send(association.foreign_key).nil?
        end

        if can_cache
          cache_key = association_cache_key(record, name, sub_include)
          can_cache = cache_key.present?
        end
      end

      json.set! name do
        json.cache_if!(can_cache, can_cache ? cache_key : nil) do
          value = record.public_send(name)
          if value.nil?
            json.null!
          else
            partial = model_partial(value)
            json.partial! partial, partial.split('/').last.to_sym => value, includes: sub_include, policy: sub_policy
          end
        end
      end
    end
  else
    if record.respond_to?(name)
      value = included_method_value(record, name, sub_include)
      if value.nil?
        json.set! name, nil
      elsif value.is_a?(::ActiveRecord::Base)
        # A record renders with its Policy, as one from an association does
        json.set! name do
          partial = model_partial(value)
          json.partial! partial, partial.split('/').last.to_sym => value, includes: sub_include, policy: sub_policy
        end
      elsif sub_records = included_records(value)
        json.set! name do
          json.array! sub_records do |sub_record|
            partial = model_partial(sub_record)
            json.partial! partial, partial.split('/').last.to_sym => sub_record, includes: sub_include, policy: sub_policy
          end
        end
      else
        # Plain JSON data renders whole; anything else, a model that isn't an
        # ActiveRecord too, has no Policy to render with, so raises
        json.set! name, included_value(record, name, value)
      end
    end
  end

end

if !record.errors.blank?
  json.set! 'errors', policy.errors
end
