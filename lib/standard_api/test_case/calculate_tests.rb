module StandardAPI
  module TestCase
    module CalculateTests
      extend ActiveSupport::Testing::Declarative

      CALCULATE_COLUMN_TYPES = [
        "smallint", "int", "integer", "bigint", "real", "double precision",
        "numeric", "interval"
      ]

      test '#calculate.json' do
        create_model

        column, selects = calculate_selects_for_test

        get resource_path(:calculate, select: selects, format: :json)
        assert_response :ok
        calculations = @controller.instance_variable_get('@calculations')
        expectations = selects.map { |s| model.send(s.keys.first, column&.name) }
        expectations = [expectations] if expectations.length > 1

        if selects.length > 1
          assert_equal expectations.map { |a| a.map { |b| b.round(9) } },
            calculations.map { |a| a.map { |b| b.round(9) } }
        else
          assert_equal expectations.map { |b| b.round(9) },
            calculations.map { |b| b.round(9) }
        end
      end

      test '#calculate.json params[:where]' do
        skip("#{model.name}'s Policy doesn't make id filterable with gt. Skipping where tests") if !where_permitted?({ id: { gt: 1 } })
        m1 = create_model
        create_model

        _column, selects = calculate_selects_for_test

        predicate = { id: { gt: m1.id } }

        get resource_path(:calculate, where: predicate, select: selects, format: :json)
        assert_response :ok
        calculations = @controller.instance_variable_get('@calculations')
        # assert_equal [selects.map { |s| model.send(s.keys.first, column.name) }],
        #   calculations
      end

      test '#calculate.json mask_for' do
        # This is just to instance @controller
        get resource_path(:calculate)

        # If #mask isn't defined by StandardAPI we don't know how to
        # test other's implementation of #mask_for. Return and don't test.
        return if @controller.method(:mask_for).owner != StandardAPI

        m = create_model

        @controller.define_singleton_method(:mask_for) do |table_name|
          { id: m.id + 100 }
        end
        if calculable_columns.any? { |column| column.name == 'id' }
          selects = [{ count: :id}, { maximum: :id }, { minimum: :id }, { average: :id }]
          expectation = [[0, nil, nil, nil]]
        else
          selects = [{ count: '*' }]
          expectation = [0]
        end
        get :calculate, select: selects, format: 'json'
        assert_response :ok
        assert_equal expectation, @controller.instance_variable_get('@calculations')
      end

      private

      # A column the Policy lets #calculate aggregate, preferring a numeric
      # one, and the selects to test with it, or count(*) without one
      def calculate_selects_for_test
        columns = calculable_columns
        math_column = columns.find { |x| CALCULATE_COLUMN_TYPES.include?(x.sql_type) }

        if math_column
          [math_column, [{ count: math_column.name }, { maximum: math_column.name }, { minimum: math_column.name }, { average: math_column.name }]]
        elsif column = columns.sample
          [column, [{ count: column.name }]]
        else
          [nil, [{ count: '*' }]]
        end
      end

    end
  end
end
