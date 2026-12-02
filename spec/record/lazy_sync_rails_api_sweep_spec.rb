# LazySync leaves the rails attributes of a loaded record unsynced until one of
# the Rails methods it overrides is called. These examples are how we know that
# the overrides are still all of them, in the Rails version the suite runs on.
RSpec.describe "lazy sync, against the Rails API of this Rails version" do
  let(:lazy_class) do
    stub_const("LazySweepProduct", Class.new(ActiveRecord::Base) do
      include AttrJson::Record

      self.table_name = "products"
      attr_json :str, :string, default: "default"
      attr_json :int, :integer, default: 0
    end)
  end

  # Syncs everything on load, as attr_json did before the sync became lazy.
  let(:eager_class) do
    stub_const("EagerSweepProduct", Class.new(lazy_class) do
      def self.attr_json_lazy_sync?
        false
      end
    end)
  end

  let!(:id) do
    lazy_class.create!(string_type: "column").id.tap do |id|
      lazy_class.where(id: id).update_all(["json_attributes = ?::jsonb", { str: "stored", int: 7 }.to_json])
    end
  end

  # Every public method that Rails (or attr_json) defines for a record, with
  # no argument and with the name of a json attribute, as far as it takes them.
  let(:calls) do
    methods = lazy_class.public_instance_methods.reject do |name|
      [Object, Kernel, BasicObject].include?(lazy_class.instance_method(name).owner) || SKIPPED.include?(name)
    end

    methods.sort.flat_map do |name|
      arity = lazy_class.instance_method(name).arity
      [([name] if arity == 0 || arity == -1), ([name, "str"] if arity == 1 || arity == -1 || arity == -2)].compact
    end
  end

  # What a call returned and what the record looks like after it, or what it raised.
  def outcome(klass, name, *args)
    seen = nil

    klass.transaction(requires_new: true) do
      record = klass.find(id)
      seen = begin
        returned = record.public_send(name, *args)
        returned = returned.attributes if returned.is_a?(ActiveRecord::Base)
        # (sorted: a lazy record may have its attributes in another order, and
        # in Rails 6.0 their names)
        returned = returned.sort_by { |key, _| key.to_s } if returned.is_a?(Hash)
        returned = returned.sort if returned.is_a?(Array) && returned.all? { |value| value.is_a?(String) }
        [returned, record.changed, record.attributes.sort].inspect
      rescue StandardError, ScriptError => e
        e.class.name
      end
      raise ActiveRecord::Rollback
    end

    # the same for both classes, and without what differs from call to call
    seen.gsub(/(lazy|eager)_?sweep/i, "").gsub(/0x\h+/, "").gsub(/\d{4}-\d\d-\d\d[ T][\d:.]+( UTC| [+-]\d{4})?/, "(time)")
  end

  # Not compared, each for the reason given.
  SKIPPED = [
    :hash,                               # of the class as well as the id
    :model_name, :to_gid_param, :to_sgid_param, # made of the name of the class
    :accessed_fields,                    # lists what was read: a lazy record has read less
    :attribute_changed_in_place?,        # nil instead of false for an attribute nothing has read
    :pretty_print_instance_variables,    # Ruby's pp, which lists our instance variable
    :unloadable,                         # of the Rails 6 autoloader: about a constant, true only the first time
    :touch_later                         # with a json attribute name: writes a time to it, saved by nothing
  ].freeze

  # Whether Rails documents a method, or marks it `# :nodoc:` where it is
  # defined. (Rails 6 has `# :nodoc` for some.)
  def documented?(name)
    file, line = lazy_class.instance_method(name).source_location
    !(file && File.exist?(file) && File.readlines(file)[line - 1].to_s.include?(":nodoc"))
  end

  let(:differing) do
    calls.reject { |call| outcome(lazy_class, *call) == outcome(eager_class, *call) }.map(&:first).uniq
  end

  it "gives what a record synced on load gives, for every public method that Rails documents" do
    expect(differing.select { |name| documented?(name) }).to eq([])
  end

  # These read or write a rails attribute as it is. Rails itself calls them
  # for the keys of an association and when it merges a loaded association:
  # see the top of AttrJson::Record::LazySync. A new name here is a new way
  # for Rails to get to an unsynced attribute: look for what calls it. (The
  # last two are of Rails main.)
  it "differs only for the undocumented methods we know" do
    known = [:_read_attribute, :_write_attribute, :_query_attribute, :init_attributes, :_read_attribute!, :read_attr]

    expect(differing.reject { |name| documented?(name) } - known).to eq([])
  end
end
