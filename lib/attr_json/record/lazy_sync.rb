# frozen_string_literal: true

require 'set'

module AttrJson
  module Record
    # Puts off #attr_json_sync_to_rails_attributes for a record loaded from the
    # db: that sync reads the whole container and builds every nested model.
    #
    # Such a record starts with every json attribute unsynced. Its value is in
    # the container, as always, but its rails attribute still holds the default.
    # An attribute is synced when it is first used:
    #
    # * our getter and setter sync that attribute
    # * the Rails methods that take the name of an attribute sync that one
    # * the Rails methods that use all the rails attributes, and a save, sync
    #   all that are left
    # * so do the reader and the writer of a container: whoever has the
    #   container can change any value in it
    #
    # A new record, a record loaded from YAML, and a record after a save or a
    # reload, are synced right away as they always were.
    #
    # The Rails methods are overridden in this file, each to sync and then call
    # `super`. Other parts of the Rails API end up in one of them (read in the
    # source of Rails 6.0 to 8.1; each is an example in
    # spec/record/lazy_rails_attribute_sync_spec.rb):
    #
    #   #[], #[]=, #increment, #toggle         read_attribute, write_attribute
    #   name?                                  our getter (#[] to Rails 6.1)
    #   name_was, name_in_database             attribute_was, attribute_in_database
    #   #inspect (from Rails 6.1)              attribute_for_inspect
    #   #serializable_hash, #as_json           our getter
    #   #assign_attributes, #update            our setter
    #   a form field                           name_came_from_user?, then
    #                                            name_before_type_cast or our getter
    #   an enum predicate                      name_for_database
    #   #save                                  the before_save callback
    #   #destroy, #delete                      freeze
    #   #with_lock, #lock!                     reload
    #
    # Dirty tracking (name_changed?, changes, changed?, ..) needs no sync: an
    # attribute that was not used has no change, synced or not.
    #
    # == What does depend on when the sync happens
    #
    # * Reading a container adds the defaults for keys the row does not have,
    #   which Rails takes for a change of the container. A record synced on
    #   load is `changed?` from the start; a lazy one once a json attribute or
    #   a container was used. A save writes the defaults either way.
    # * A callback that runs before the sync on load (an after_find, or an
    #   after_initialize declared ahead of AttrJson::Record) reads the stored
    #   value from a rails attribute, where it used to read the default. If it
    #   uses a json attribute, its record syncs on load as it always did.
    # * Methods that Rails does not document, such as `_read_attribute`, see
    #   the default of an unsynced attribute. Rails itself uses them in three
    #   places where a json attribute can be: the reader `alias_attribute`
    #   generates, the keys of an association, and the records of a collection
    #   association loaded with some of them in memory. For the first two see
    #   .attr_json_lazy_sync?, for the third #changed_attribute_names_to_save.
    # * `record[:json_attributes]` hands out the container without a sync,
    #   unlike `record.json_attributes`: we use it ourselves.
    module LazySync
      extend ActiveSupport::Concern

      included do
        # Rails runs this for a record loaded from the db only: not for a new
        # one, a `dup`, or what a record `becomes`, which sync when initialized.
        # (`persisted?`, as Rails also runs it for a new record loaded from YAML.)
        #
        # set_callback and not after_find, for this to run before every
        # after_find callback of the class, also those declared ahead of
        # AttrJson::Record: one that uses a json attribute has to find the
        # record lazy. (Rails runs the callbacks of after_find in the order
        # they were declared, and one set with set_callback before all of them.)
        set_callback(:find, :after) do
          @attr_json_synced_names = Set.new if persisted? && self.class.attr_json_lazy_sync?
        end

        # A save replaces the rails attributes with new objects. Rails keeps
        # the old ones, to answer `name_before_last_save` and for a transaction
        # rollback to bring back, so they have to be synced by now. And synced
        # before Rails works out what to save: the sync puts into the container
        # what the rails attribute made of a value (`normalizes`).
        before_save do
          attr_json_lazy_sync_all
        end
      end

      # == About one attribute, whose name is the first argument
      #
      # These read that rails attribute, or write it: Rails then compares with
      # the value it had, which has to be the one from the db.

      def read_attribute(attr_name);                  attr_json_lazy_sync(attr_name); super; end
      def write_attribute(attr_name, value);          attr_json_lazy_sync(attr_name); super; end
      def read_attribute_before_type_cast(attr_name); attr_json_lazy_sync(attr_name); super; end
      def attribute_present?(attr_name);              attr_json_lazy_sync(attr_name); super; end
      def attribute_for_inspect(attr_name);           attr_json_lazy_sync(attr_name); super; end
      def attribute_was(attr_name);                   attr_json_lazy_sync(attr_name); super; end
      def attribute_in_database(attr_name);           attr_json_lazy_sync(attr_name); super; end

      # == About all attributes
      #
      # attributes, attributes_before_type_cast, encode_with (for YAML) and, to
      # Rails 7.1, pretty_print read all the rails attributes. freeze makes
      # them unwritable, also as the last step of #destroy and #delete. touch
      # replaces them as a save does, without the callback.
      #
      # dup, clone and becomes make another record of this one. clone and
      # becomes share the rails attributes with it; dup and clone copy
      # @attr_json_synced_names to it. With nothing left to sync here, the
      # other record does what it always did: sync when initialized (dup,
      # becomes), or not at all (clone).

      def attributes;                  attr_json_lazy_sync_all; super; end
      def attributes_before_type_cast; attr_json_lazy_sync_all; super; end
      def encode_with(coder);          attr_json_lazy_sync_all; super; end
      def pretty_print(pp);            attr_json_lazy_sync_all; super; end
      def dup;                         attr_json_lazy_sync_all; super; end
      def clone(**options);            attr_json_lazy_sync_all; super; end
      def becomes(klass);              attr_json_lazy_sync_all; super; end
      def freeze;                      attr_json_lazy_sync_all; super; end
      def touch(*names, time: nil);    attr_json_lazy_sync_all; super; end

      # Not one of those, but what Rails calls on a record that a collection
      # association has in memory, right before it copies the attributes of the
      # same row, newly loaded, over that record. From Rails 7.1 it writes them
      # with `_write_attribute`, which is not ours to override: an unsynced
      # record would take each value for a change. Synced, it gets the values
      # it has. (CollectionAssociation#merge_target_lists. Spec: "a record that
      # Rails merges into a collection association".)
      def changed_attribute_names_to_save; attr_json_lazy_sync_all; super; end

      # == Reload
      #
      # Rails takes the rails attributes of a newly loaded record, none of them
      # synced. They are synced now and not lazily: if this is in a transaction
      # that is rolled back, Rails compares them to the ones from before the
      # transaction, and would take a default for a change. (Spec: "a rolled
      # back transaction that saved and reloaded the record".)
      def reload(options = nil)
        super.tap { attr_json_sync_to_rails_attributes }
      end

      # == Load from YAML
      #
      # Rails runs the callbacks of a find for it, but the rails attributes are
      # the ones that were dumped, with their changes, not those of a row:
      # synced right away, as they always were.
      def init_with(coder)
        super.tap { attr_json_sync_to_rails_attributes }
      end

      # == What depends on the Rails version
      #
      # Two methods like those above that older Rails does not have. (Asked of
      # their module, as asking ActiveRecord::Base would load it too early.)

      if ActiveRecord::AttributeMethods::BeforeTypeCast.method_defined?(:attributes_for_database) # Rails 7.0
        def attributes_for_database; attr_json_lazy_sync_all; super; end
      end

      if ActiveRecord::AttributeMethods::BeforeTypeCast.method_defined?(:read_attribute_for_database) # Rails 7.1
        def read_attribute_for_database(attr_name); attr_json_lazy_sync(attr_name); super; end
      end

      # Rails 6.0 #inspect reads all the rails attributes, where later ones
      # call attribute_for_inspect.
      if ActiveRecord.version < Gem::Version.new("6.1")
        def inspect; attr_json_lazy_sync_all; super; end
      end

      # For the copy that #changed_attribute_names_to_save is about, Rails main
      # also reads the newly loaded row with `_read_attribute`, and this is the
      # only method it calls on that record first. (`release`, as 8.2.0.alpha
      # comes before 8.2.)
      if ActiveRecord.version.release >= Gem::Version.new("8.2")
        def attribute_names; attr_json_lazy_sync_all; super; end
      end

      # == For each json attribute
      #
      # The methods Rails generates with the name of an attribute in them that
      # use its rails attribute and end up in none of the methods above.
      # .attr_json_define_lazy_sync_methods overrides them, next to our getter
      # and setter. Rails 6.0 has no `name_for_database`.
      GENERATED_METHOD_SUFFIXES = %w[_before_type_cast _for_database _came_from_user? _will_change!]
      GENERATED_METHOD_SUFFIXES.delete("_for_database") if ActiveRecord.version < Gem::Version.new("6.1")
      GENERATED_METHOD_SUFFIXES.freeze

      private

      # @attr_json_synced_names is the Set of the names of the json attributes
      # synced so far, in a record loaded from the db that has some left to
      # sync. In every other record it is nil.

      # Before the rails attribute of this name is used. Syncs it, if it is a
      # json attribute not synced yet.
      def attr_json_lazy_sync(attr_name)
        synced = @attr_json_synced_names
        return if synced.nil?

        registry = self.class.attr_json_registry
        # (Rails takes any object for a name, such as nil)
        definition = registry[attr_name] if attr_name.respond_to?(:to_sym)
        # (added first: the sync itself calls read_attribute and write_attribute)
        return unless definition && synced.add?(definition.name)

        attr_json_sync_definitions({ definition.container_attribute => [definition] })
        # (none left: from here on as fast as a record that never was lazy)
        @attr_json_synced_names = nil if synced.size == registry.definitions.size
      rescue
        # (a type that raises: to raise again next time, not answer the default)
        synced.delete(definition.name) if definition
        raise
      end

      # Before all the rails attributes are used. Syncs those not synced yet.
      def attr_json_lazy_sync_all
        synced = @attr_json_synced_names
        return if synced.nil?

        # (set first: the sync itself calls read_attribute and write_attribute)
        @attr_json_synced_names = nil
        unsynced = self.class.attr_json_registry.definitions.reject { |definition| synced.include?(definition.name) }
        attr_json_sync_definitions(unsynced.group_by(&:container_attribute))
      rescue
        @attr_json_synced_names = synced
        raise
      end

      class_methods do
        # Whether records of this class loaded from the db sync lazily. A class
        # can override this to return false, to sync on load.
        #
        # Not when Rails reads a json attribute of this class directly, with
        # nothing for us to override: in the reader alias_attribute generates,
        # and as a key of an association. (Asked for each loaded record, so
        # that a later declaration is noticed, and written not to allocate
        # more than the list of associations.)
        def attr_json_lazy_sync?
          attribute_aliases.each_value { |name| return false if attr_json_registry.has_attribute?(name) }
          reflect_on_all_associations.each { |reflection| return false if attr_json_association_key?(reflection) }
          true
        end

        private

        # Whether a key that this class holds for the association is a json
        # attribute: the foreign key (and type) of a belongs_to, or what another
        # association has for its `primary_key`.
        def attr_json_association_key?(reflection)
          if reflection.macro == :belongs_to
            attr_json_key?(reflection.foreign_key) ||
              (reflection.options[:polymorphic] && attr_json_key?(reflection.foreign_type))
          else
            attr_json_key?(reflection.options[:primary_key])
          end
        end

        # +key+ is a name, several for a composite key, or nil
        def attr_json_key?(key)
          if key.is_a?(Array)
            key.any? { |name| attr_json_registry.has_attribute?(name) }
          else
            !key.nil? && attr_json_registry.has_attribute?(key)
          end
        end

        # Called by attr_json for each attribute.
        def attr_json_define_lazy_sync_methods(definition)
          name = definition.name
          container_attribute = definition.container_attribute

          _attr_jsons_module.module_eval do
            GENERATED_METHOD_SUFFIXES.each do |suffix|
              define_method("#{name}#{suffix}") { attr_json_lazy_sync(name); super() }
            end

            # And for its container, once: the reader and the writer that
            # callers use. We read a container with #[], which has no sync.
            # (Rails generates neither for a table it does not see, such as a
            # temporary one, and finds the attribute in method_missing.)
            unless method_defined?(container_attribute)
              define_method(container_attribute) do
                attr_json_lazy_sync_all
                defined?(super) ? super() : self[container_attribute]
              end

              define_method("#{container_attribute}=") do |value|
                attr_json_lazy_sync_all
                defined?(super) ? super(value) : self[container_attribute] = value
              end
            end
          end
        end
      end
    end
  end
end
