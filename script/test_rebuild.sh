#!/usr/bin/env bash
# 验证编译入口与各层输出。所有 Jiang 源码用例都交给独立构建的编译器。
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD_DIR="${BUILD_DIR:-$PWD/build}"
export BUILD_DIR
source script/llvm_env.sh
# macOS 测试 runner 还要单独构建 SDK 路径查询工具。工具本身使用种子构建。
BOOTSTRAP_BIN="${BOOTSTRAP_BIN:-$PWD/build/rebuild-0.7/bootstrap/bin/jiangc.next}"
if [ "$(uname -s)" = Darwin ]; then jiang_ensure_build_helper; fi
export JIANGC="${JIANGC:-$BUILD_DIR/bin/jiangc.next}"
export TEST_WORK_ROOT="$BUILD_DIR/tests"
TEST_ROOT=test/rebuild bash script/test.sh
cases='function/fail/callee_not_function|type/fail/main_(return_type_mismatch|parameter_not_supported)'
cases="$cases|runtime/run/main_(uint8_|unit_)?return_code|token/fail/missing_block_right_brace"
cases="$cases|ownership/check/defer_scope_cleanup|ownership/fail/defer_control_flow"
cases="$cases|control_flow/run/condition_loop|constant/run/comptime_block_cleanup"
cases="$cases|ownership/fail/local_infer_drops_rhs_mutability"
cases="$cases|control_flow/check/definite_assignment_if_else(_return)?"
cases="$cases|control_flow/fail/(local_maybe_uninitialized|use_before_initialization)"
cases="$cases|ownership/fail/(immutable_definite_assignment_reassign|local_infer_requires_initializer)"
cases="$cases|constant/check/global_const_(literal|control_flow|custom_init)"
cases="$cases|constant/run/global_const_(reference|custom_init|block_state)"
cases="$cases|constant/run/global_const_optional_(result|import)"
cases="$cases|constant/run/global_const_(literal|control_flow|float|numeric_cast)"
cases="$cases|constant/run/(numeric_cast_signedness|global_const_pointer_erasure)"
cases="$cases|constant/fail/global_const_(pointer_erasure_(dead|type)|scalar_view_(dead|width))"
cases="$cases|type/check/raw_pointer_low_level_ops|type/fail/(addr|cast)_requires_unsafe_context"
cases="$cases|type/fail/(unsafe_call_requires_context|cast_type_arg_required|pointer_operation_base_required)"
cases="$cases|type/fail/(pointer_set_(requires_mutable_pointee|type_mismatch)|void_pointer_(get|set))"
cases="$cases|constant/run/(local_const_value|comptime_finite_recursion)"
cases="$cases|constant/run/local_const_aggregate"
cases="$cases|constant/run/(const_array_names|comptime_block_aggregate)"
cases="$cases|constant/fail/const_array_(bool|negative|runtime_shadow)"
cases="$cases|generic/fail/array_count_local_value_not_const_generic"
cases="$cases|generic/run/recursive_instance_worklist"
cases="$cases|generic/check/nominal_type_parameter_raw_pointer_use"
cases="$cases|generic/check/where_(array_wildcard|dependent_const_pattern|mixed_arguments|pattern_bindings)"
cases="$cases|generic/fail/where_(array_wildcard_element|mixed_arguments_(binding|const|named|type))"
cases="$cases|generic/fail/where_dependent_const_pattern_(bool_as_int|float|null|string|type|value)"
cases="$cases|generic/fail/where_pattern_binding_(array|error|optional|owner|raw|reference|slice|sliceref|tuple)"
cases="$cases|generic/check/(call_and_where|explicit_self_trait_method|generic_param_duplicate_inline_where_bound)"
cases="$cases|generic/check/(negative_trait_bound|trait_static_without_keyword|where_bound_(forwarded_call|method))"
cases="$cases|generic/fail/trait_method_(signature|parameter_lifetime)_mismatch"
cases="$cases|generic/check/associated_type_(nested_signature|struct_direct_impl|where_projection)"
cases="$cases|runtime/run/core_contiguous_array_methods"
cases="$cases|generic/check/builtin_contiguous_builtin_types"
cases="$cases|generic/check/(builtin_contiguous_trait|trait_list_assoc_binding|where_trait_assoc_binding_call)"
cases="$cases|generic/check/associated_const_(decl|trait_binding_call|trait_default)"
cases="$cases|generic/fail/(associated_const_trait_binding_call_mismatch|missing_associated_const_impl)"
cases="$cases|generic/fail/(associated_constraint_requires_trait|associated_type_(bound|where_projection)_not_satisfied)"
cases="$cases|generic/fail/(missing_associated_type_impl|projected_associated_type_missing)"
cases="$cases|generic/fail/(trait_bound_assoc_binding_missing|where_trait_assoc_binding_call_mismatch)"
cases="$cases|generic/fail/trait_companion_associated_(any|receiver|vtable)"
cases="$cases|lifetime/check/trait_associated_lifetime_contract"
cases="$cases|generic/fail/(generic_param_inline_bound_unsatisfied|missing_trait_method_impl|trait_parent_cycle)"
cases="$cases|generic/run/trait_(default_method|default_method_generic_bound|overloaded_default_method)"
cases="$cases|generic/run/(generic_trait_method_static_dispatch|generic_hasher_method)"
cases="$cases|generic/check/trait_object_mutable_self_supported|generic/run/generic_trait_object_vtable"
cases="$cases|generic/run/trait_object_(any_borrowed|any_method|any_reference_method|function_pointer|method_args)"
cases="$cases|generic/fail/trait_companion_(bound_not_satisfied|receiver_not_trait|type_arg)"
cases="$cases|generic/fail/trait_(object_move_receiver_not_supported|vtable_type_private)"
cases="$cases|constant/run/global_const_trait_(function|generic|mutable|object)"
cases="$cases|constant/fail/global_const_trait_(external|function_escape|wrong_receiver)"
cases="$cases|constant/run/global_const_trait_(extension_patterns|owned|owned_generic)"
cases="$cases|generic/run/trait_object_(new_drop|owner_optional_payload_ref|owner_zero_sized_receiver)"
cases="$cases|generic/run/trait_object_owner_ref_(dispatch|function_pointer|keeps_owner|method_args)"
cases="$cases|package/check/trait_object_api_lib/lib|package/run/trait_object_api_app/main"
cases="$cases|lifetime/check/trait_object_field_path_contract"
cases="$cases|lifetime/fail/(callback_contract_only_overload|rawfn_named_lifetime_contract_mismatch)"
cases="$cases|lifetime/fail/trait_object_(method_return_local_escape|field_path_contract_dead_field)"
cases="$cases|generic/check/builtin_hashable_where_bound|generic/run/generic_trait_default_dispatch"
cases="$cases|generic/check/(generic_extend_owner_params|extension_method_result_constraint|extension_where_visibility)"
cases="$cases|generic/fail/extension_(where_visibility_mismatch|non_movable_bound_transfer)"
cases="$cases|generic/fail/extension_copy_bound_no_(nominal|sibling)_leak"
cases="$cases|import/check/(private_extension_dep|public_extension_reexport(_leaf|_mid)?)"
cases="$cases|import/fail/private_extension_not_imported|constant/run/global_const_extension_getter"
cases="$cases|type/check/(builtin_extend_user_module|extend_ref_generic_target|generic_extend_builtin_owner_params)"
cases="$cases|type/check/(primitive_type_extension_namespaces|type_pattern_extension_targets)"
cases="$cases|type/fail/(bodyless_extend_core_only|extend_unbound_generic_target|extend_unbound_pattern_parameter)"
cases="$cases|type/fail/(extension_pattern_ambiguous_member|self_type_arg_not_allowed|(fn|tuple)_type_extend_not_supported)"
cases="$cases|type/run/(concrete_generic_extension_self|extension_overload_applicability)"
cases="$cases|generic/check/const_generic_(array_extension|sentinel_slice_extension|array_where_pattern)"
cases="$cases|generic/check/const_generic_(sentinel_slice_self_receiver_args|decl_scope)"
cases="$cases|generic/check/extension_const_signature_retry|runtime/run/builtin_type_extension_const_receiver_body"
cases="$cases|type/check/builtin_(nominal|type)_extension_receivers"
cases="$cases|type/check/(const_type_pattern_extension_targets|extend_ref_wildcard_target|extend_slice_name_target)"
cases="$cases|type/check/(generic_extend_specialized_target|type_layer_extension_member)"
cases="$cases|type/fail/(extend_generic_param_type_mismatch|type_layer_extension_where_mismatch)"
cases="$cases|lifetime/check/(implicit_trait_lifetime_contract|trait_self_lifetime_contract)"
cases="$cases|lifetime/fail/trait_method_lifetime_contract_mismatch"
cases="$cases|generic/run/(conditional_owner_method_constraint|generic_aggregate_equality|optional_payload_equality)"
cases="$cases|generic/run/(equatable_reference_operator|generic_equatable_operator_dispatch)"
cases="$cases|generic/fail/(conditional_owner_method_constraint_unsatisfied|generic_aggregate_equality_missing_bound)"
cases="$cases|constant/fail/(global_const_fn_adapter_escape|global_const_fn_adapter_external)"
cases="$cases|constant/run/(fn_adapter_generic_runtime|global_const_fn_adapter_generic)"
cases="$cases|function/check/(fn_contract_names|imported_fn_contract_names|owned_lambda_call_argument)"
cases="$cases|function/check/partial_fn_contract_names"
cases="$cases|function/fail/(brace_closure_missing_arrow|duplicate_fn_contract_name)"
cases="$cases|function/fail/(fn_constructor_requires_rawfn|fn_copy_requires_move|fn_not_rawfn)"
cases="$cases|function/fail/(fn_ptr_unsupported|fnonce_borrowed_call|fnonce_use_after_call)"
cases="$cases|function/fail/(lambda_effect_context_required|lambda_fn_owned_ref_direct_call)"
cases="$cases|function/fail/(lambda_fn_owned_use_after_move|lambda_fn_return_noncapturing)"
cases="$cases|function/fail/(self_method_not_bound_fn|self_method_not_bound_fn_arg)"
cases="$cases|function/fail/(trailing_closure_duplicate_argument|trailing_closure_multiple)"
cases="$cases|function/fail/(trailing_closure_positional_no_skip|trailing_closure_required_parameter)"
cases="$cases|function/run/(fn_from_rawfn|lambda_fn|lambda_fn_owned_noncapturing|unused_rawfn_adapter)"
cases="$cases|function/run/lambda_fn_reference_handle_capture_value"
cases="$cases|generic/run/(generic_fn_lambda_arg|generic_fn_lambda_inferred_arg|generic_fn_lambda_result_arg)"
cases="$cases|generic/run/generic_fn_lambda_uint8_inferred_arg"
cases="$cases|lifetime/check/(aggregate_lifetime_paths|canonical_named_callable_contract)"
cases="$cases|lifetime/check/(explicit_empty_lifetime_contract|imported_fn_named_lifetime_contract)"
cases="$cases|lifetime/check/(indirect_fn_named_lifetime_contract|indirect_fn_positional_lifetime_contract)"
cases="$cases|lifetime/check/(indirect_parameter_lifetime_constraint|lambda_field_path_contract)"
cases="$cases|lifetime/fail/(callable_carried_shape_mismatch|callable_product_lifetime_local_escape)"
cases="$cases|lifetime/fail/(canonical_fn_positional_lifetime_path|cross_fn_lifetime_constraint)"
cases="$cases|lifetime/fail/(default_fn_lifetime_contract_is_empty|indirect_fn_local_reference_escape)"
cases="$cases|lifetime/fail/indirect_fn_return_source_restricted"
cases="$cases|lifetime/fail/(indirect_parameter_lifetime_constraint_missing|indirect_shared_parent_write)"
cases="$cases|lifetime/fail/(lambda_field_path_contract_dead_field|lambda_fn_named_lifetime_contract_mismatch)"
cases="$cases|lifetime/fail/unknown_fn_lifetime_contract_name"
cases="$cases|lifetime/run/(indirect_shared_reborrow|rawfn_to_fn_reference_contract)"
cases="$cases|function/check/inline_attribute|function/fail/inline_attribute_trait_signature"
cases="$cases|type/fail/inline_attribute_struct"
cases="$cases|function/check/mutable_binding_not_in_signature|generic/check/alias_attribute_order"
cases="$cases|function/run/lambda_rawfn|constant/run/global_const_indirect_call"
cases="$cases|type/check/extern_c(_block)?_unsafe_context|type/fail/extern_(block|c)_requires_unsafe_context"
cases="$cases|type/check/nested_(mutable_pointer_extern|ffi_pointer_type)|type/check/sentinel_string_(types|handle_type)"
cases="$cases|constant/fail/(extern_builtin_user_source|global_const_indirect_external)"
cases="$cases|import/check/extern_(block|escaped_identifier)|import/fail/extern_function_body"
cases="$cases|syntax/check/keyword_options"
cases="$cases|import/fail/(unterminated_escaped_identifier|escaped_identifier_alias_name)"
cases="$cases|runtime/run/sentinel_string_(default_parameter|literal|literal_c_abi)"
cases="$cases|function/fail/send_callable_non_function|type/fail/effect_requires_function_type"
cases="$cases|type/fail/(effect_keyword_order|do_effect_block_removed)"
cases="$cases|function/fail/lambda_arity|function/fail/lambda_expected_type_required"
cases="$cases|function/fail/lambda_rawfn_captures|function/fail/lambda_rawfn_implicit_capture"
cases="$cases|function/fail/lambda_return_type_mismatch|function/fail/trailing_closure_last_parameter_type"
cases="$cases|function/run/(function_pointer_overload|self_method_function_pointer)"
cases="$cases|function/fail/(fn_result_parameter_type|fn_slice_value_(parameter|return)_type)"
cases="$cases|lifetime/check/imported_explicit_empty_lifetime_contract|nominal/fail/named_init_not_function_value"
cases="$cases|constant/run/const_nested_type_argument|constant/fail/global_const_indirect_(borrow_escape|recursion)"
cases="$cases|type/fail/alias_type_cycle|generic/check/(alias_attribute_leaf|const_generic_constraint_syntax)"
cases="$cases|generic/run/alias_attribute_(import|eval)"
cases="$cases|generic/fail/alias_attribute_(import_no_leak|no_leak|order_unresolved)"
cases="$cases|generic/run/const_generic_enum_value|generic/check/const_where_expected_member"
cases="$cases|generic/fail/const_where_value_mismatch"
cases="$cases|generic/run/const_generic_(array_identity|canonical_where|deinit_instance|mixed_arg_order)"
cases="$cases|generic/run/const_generic_struct_(field|param)_identity"
cases="$cases|generic/check/const_generic_(array_syntax|param_decl|sentinel_array_syntax|value_type_arg)"
cases="$cases|generic/check/(const_generic_sentinel_slice_syntax|sentinel_const_generalized)"
cases="$cases|generic/run/const_generic_sentinel_slice_identity|constant/run/const_array_generic_sentinel"
cases="$cases|generic/fail/(sentinel_const_non_copyable_element|sentinel_value_local_value_not_const_generic)"
cases="$cases|generic/check/(negative_mutable_bound|nested_type_args_and_shift|trailing_comma)"
cases="$cases|generic/fail/(array_count_requires_const_generic|conflicting_const_constraint)"
cases="$cases|generic/fail/const_generic_(legacy_param_syntax|missing_value_arg|param_type_position)"
cases="$cases|generic/fail/const_generic_value_arg_(global_not_const|string_literal)"
cases="$cases|generic/fail/generic_(copy_requires_bound|param_bound_requires_trait|type_arg_arity_mismatch)"
cases="$cases|generic/fail/(initializer_without_expected_type|negative_mutable_bound_struct)"
cases="$cases|generic/run/(initializer_expected_type_inference|named_init_expected_type)"
cases="$cases|generic/fail/initializer_(partial_type_conflict|unresolved_type_hole)"
cases="$cases|generic/fail/named_init_without_expected_type"
cases="$cases|generic/fail/(optional_payload_equality_type_mismatch|trailing_comma_trait_list|unbound_generic_member)"
cases="$cases|generic/run/const_generic_(array_param_identity|forwarding|value_identity)"
cases="$cases|generic/run/where_dependent_named_value|generic/fail/where_const_call_pair"
cases="$cases|generic/check/copyable_bound_copy"
cases="$cases|generic/fail/(generic_non_movable_bound_transfer|negative_mutable_bound_rejects_mutable|non_trait_where_bound)"
cases="$cases|ownership/check/(copy_marker_trait|ref_mutable_binding_does_not_change_type)"
cases="$cases|constant/run/global_const_(owned_slice|owned_drop|aggregate_argument)"
cases="$cases|type/fail/sentinel_(literal_must_match_element|value_out_of_range)"
cases="$cases|constant/run/comptime_block_(value|statement|nested|return|const_context)"
cases="$cases|constant/fail/(local_const_(mutable|assignment|runtime)|float_cast_(infinity|nan|overflow))"
cases="$cases|constant/fail/(recursive_global_const(_function|_transitive)?|comptime_(branch_quota|recursion_limit))"
cases="$cases|constant/fail/comptime_block_runtime"
cases="$cases|constant/fail/global_static_initializer_(assert|call|runtime_read)"
cases="$cases|literal/check/(primitive_literals|string_and_char_escape_tokens|string_literal_targets)"
cases="$cases|literal/fail/(bool|float|char|string)_literal_to_int|literal/fail/string_literal_to_array"
cases="$cases|literal/fail/empty_(binary|hex|octal)_literal|literal/fail/unterminated_(char|string)_literal"
cases="$cases|literal/fail/invalid_(char_contents|string_escape|unicode_escape)"
cases="$cases|literal/run/(string_line_continuation|string_literal_escape_values|unicode_escape_literals)"
cases="$cases|token/check/comments_and_whitespace|token/fail/(unexpected_character|unicode_punctuation)"
cases="$cases|token/fail/missing_(call_right_paren|generic_gt|type_bracket)"
cases="$cases|aggregate/check/nested_array_and_tuple_literal|constant/check/public_global_const_literal"
cases="$cases|constant/run/global_const_(string_(operations|slice_result|value)|struct_slice)"
cases="$cases|constant/fail/global_const_string_(past_borrow|pointer_bounds|sentinel_bounds|slice_bounds|write)"
cases="$cases|constant/fail/global_const_((element_erasure|scalar_view)_readonly|slice_view_bounds)"
cases="$cases|function/run/indirect_struct_call_arg|ownership/run/trivial_drop_result"
cases="$cases|runtime/run/(mutable_|sentinel_)?slice_name_ptr_intrinsic"
cases="$cases|runtime/run/(slice_name_ptr_from_range_intrinsic|slice_syntax_matrix)"
cases="$cases|runtime/run/sentinel_(array_storage|slice_syntax|slice_cast(_to_plain)?|type_size)"
cases="$cases|runtime/run/optional_slice_conversion|function/fail/empty_array_call_slice_storage"
cases="$cases|type/check/(borrowed_slice_value_type|builtin_slice_name|named_const_arg_builtin_types)"
cases="$cases|type/check/(optional_call_argument_lift|ref_slice_value_equivalence)"
cases="$cases|constant/fail/global_const_array_(negative_allocation|out_of_bounds|uninitialized)"
cases="$cases|constant/fail/global_const_(double_free|free_stack|freed_storage|string_free)"
cases="$cases|constant/fail/global_const_element_erasure_(dead|free|type)"
cases="$cases|constant/fail/global_const_element_pointer_(free|past_allocation|past_borrow|past_end|reinitialized)"
cases="$cases|constant/fail/global_const_slice_(empty_freed|free_interior|freed|invalid_bounds|reinitialized)"
cases="$cases|constant/fail/global_const_slice_null_(negative|offset|read|subslice|upper)"
cases="$cases|constant/run/global_const_element_(erasure|pointer)"
cases="$cases|type/check/ref_intrinsic_handle_identity|constant/fail/global_const_slice_escape"
cases="$cases|runtime/run/owned_sentinel_slice_(borrow|drop_free)"
cases="$cases|runtime/run/owned_slice_(value_new|borrow|drop_elements)"
cases="$cases|runtime/run/(alloc_intrinsic|alloc_count_intrinsic|many_pointer_slice|raw_pointer_null_compare)"
cases="$cases|runtime/run/allocation_(failure|negative_count|size_overflow)_traps"
cases="$cases|type/fail/alloc_(array_removed|count_type_mismatch|many_removed|requires_unsafe_context)"
cases="$cases|type/fail/many_pointer_open(_tail)?_slice|type/fail/(raw|many)_pointer_ref_handle"
cases="$cases|type/fail/ptr_requires_unsafe_context"
cases="$cases|type/fail/(mutable_raw_pointer_index_set|raw_pointer_index)_requires_unsafe"
cases="$cases|type/fail/raw_pointer_(index_set_requires_mutable|mutable_binding_cannot_set)"
cases="$cases|type/fail/void_pointer_index_(get|set)"
cases="$cases|type/fail/sentinel_(pointer_type_removed|slice_to_plain_slice_implicit)"
cases="$cases|runtime/run/global_variable_read_write|import/check/global_symbol_(a|b)"
cases="$cases|import/check/(declarations|import_dep|private_dep|public_reexport(_leaf|_mid)?)"
cases="$cases|import/check/local_value_shadows_module_dep"
cases="$cases|import/check/alias_import_(comptime|expression|forward|leaf|public|reexport|return)"
cases="$cases|import/run/alias_import_selected|import/fail/alias_import_(local_escape|statement_scope)"
cases="$cases|import/fail/(private_visibility|public_reexport_not_flattened|import_not_found|alias_star_missing)"
cases="$cases|import/fail/(alias_local_scope|alias_star_local)"
cases="$cases|import/check/alias_star_(conditional_mid|leaf|mid|namespace_(path|public)_mid)"
cases="$cases|import/check/import_star_(direct|leaf|mid|private_mid|public_reexport)"
cases="$cases|import/run/alias_star(_conditional(_public)?|_forward_const)?"
cases="$cases|import/run/alias_star_namespace(_conditional|_legacy|_path|_public)?"
cases="$cases|import/fail/(alias_star_(namespace_path_private|private)|import_star_private_not_reexported)"
cases="$cases|literal/run/integer_literals_and_switch"
cases="$cases|aggregate/fail/(empty_array_literal|array_literal_element_type_mismatch)"
cases="$cases|aggregate/fail/array_length_inference_(element_type_mismatch|requires_array_initializer)"
cases="$cases|function/fail/empty_array_call_(length|nested_element|unbound_generic)"
cases="$cases|runtime/run/global_array_variable_index"
cases="$cases|runtime/run/fixed_array_open_slice|control_flow/check/for_in_slice"
cases="$cases|type/check/(slice_expr|type_info_implicit_ops)|type/fail/plain_array_to_sentinel_slice"
cases="$cases|type/fail/slice_value_(field|local|non_uint8|param|return)_value"
cases="$cases|ownership/fail/borrowed_slice_from_array_literal|lifetime/run/shared_slice_last_use"
cases="$cases|lifetime/check/(explicit_multiple_slice_sources|return_parameter_slice)"
cases="$cases|lifetime/check/(explicit_slice_return_call|return_slice_through_local)"
cases="$cases|lifetime/check/(explicit_receiver_product_whole_return|field_lifetime_multiple_owners)"
cases="$cases|lifetime/check/(annotations|explicit_region_generic_composition|structural_generic_shape)"
cases="$cases|lifetime/check/(generic_container_reference_parameter_constraint|generic_outlives_empty_shape)"
cases="$cases|lifetime/check/generic_raw_(outlives_declaration_only|storage_return_projection)"
cases="$cases|lifetime/check/(imported_structural_generic_contract|raw_pointer_logical_storage)"
cases="$cases|lifetime/check/structural_generic_(alternative|composition|lifetime_name|nested_lifetime_name)"
cases="$cases|lifetime/fail/(duplicate_generic_lifetime_name|generic_lifetime_name_(region_conflict|requires_type_argument))"
cases="$cases|lifetime/fail/(generic_outlives_structural_shape_escape|imported_structural_generic_contract_escape)"
cases="$cases|lifetime/fail/((imported_)?raw_pointer_generic_outlives_escape|raw_pointer_known_shape_scalar_binding)"
cases="$cases|lifetime/fail/structural_generic_(lifetime_name_escape|occurrence_wrong_origin)"
cases="$cases|ownership/check/raw_(pointer|storage)_reference_nll"
cases="$cases|lifetime/check/generic_(borrow_shape|explicit_region_positional_binding|outlives_structural_shape)"
cases="$cases|lifetime/check/generic_container_(field|method|return)_projection"
cases="$cases|lifetime/check/generic_(reference_return_copy|region_field_binding|region_shape_substitution)"
cases="$cases|lifetime/check/(generic_slice_reference_shape|inferred_region_(empty_position|shape))"
cases="$cases|lifetime/fail/(direct_contract_only_overload|empty_generic_region_contract|phantom_generic_lifetime_name)"
cases="$cases|lifetime/fail/generic_(borrow_shape_local_escape|nominal_field_lifetime_relation)"
cases="$cases|lifetime/fail/generic_region_outlives_violation"
cases="$cases|lifetime/fail/inferred_region_(default_escape|empty_position_mismatch|missing_binding|parameter_order)"
cases="$cases|lifetime/fail/invalid_inferred_region_source"
cases="$cases|lifetime/check/(field_lifetime_parameter_inferred|field_region_vector_flow)"
cases="$cases|lifetime/check/(field_sensitive_return_flow|forward_structural_shape)"
cases="$cases|lifetime/check/(implicit_move_receiver_unique_root|imported_field_path_contract)"
cases="$cases|lifetime/check/(lifetime_region_expressions|nominal_field_lifetime_relation)"
cases="$cases|lifetime/check/(nominal_region_preserves_slice_shape|nominal_without_region_is_empty)"
cases="$cases|lifetime/check/(nominal_without_region_structural_reference|projected_product_value_flow)"
cases="$cases|lifetime/check/(public_region_function_contract|region_field_bindings|region_outlives_flow)"
cases="$cases|lifetime/check/region_target_declared_once|lifetime/check/reference_shape_scalar_broadcast"
cases="$cases|lifetime/check/reference_public_region_projection|nominal/check/mutable_reference_field"
cases="$cases|lifetime/check/(cyclic_lifetime_constraints|implicit_receiver_shape_compatible)"
cases="$cases|lifetime/check/imported_(implicit_lifetime_contract|parameter_lifetime_constraint|region_field_binding)"
cases="$cases|lifetime/check/parameter_lifetime_constraint"
cases="$cases|lifetime/check/(multiple_lifetime_annotations|projected_return_life_target)"
cases="$cases|lifetime/fail/duplicate_(callable_life_target|parameter_lifetime_target)"
cases="$cases|lifetime/fail/(empty_function_life_position|implicit_receiver_shape_mismatch)"
cases="$cases|lifetime/fail/implicit_lifetime_(shape_mismatch|zero_inputs)"
cases="$cases|lifetime/fail/imported_(implicit_lifetime_local_escape|parameter_lifetime_constraint_violation)"
cases="$cases|lifetime/fail/(incompatible_function_life_shapes|lifetime_meet_empty_shape)"
cases="$cases|lifetime/fail/lifetime_(meet|product)_source_shape_mismatch"
cases="$cases|lifetime/fail/(missing|overlapping)_callable_life_target"
cases="$cases|lifetime/fail/parameter_lifetime_constraint_((reference_)?call_violation|local_escape|shape_mismatch)"
cases="$cases|lifetime/fail/(private_field_lifetime_contract|self_lifetime_on_free_function|unknown_lifetime_name)"
cases="$cases|ownership/check/(borrowed_field_pointee_owner_mutation|mutable_reference_field_call_reborrow)"
cases="$cases|ownership/check/(nested_receiver_arena_value_borrow|nested_region_receiver_after_borrow)"
cases="$cases|ownership/check/receiver_region_pointee_method_borrow|ownership/fail/nested_receiver_pointee_mutation"
cases="$cases|lifetime/check/((enum_adt|payload_enum)_region_field_binding|field_region_vector_bindings)"
cases="$cases|lifetime/check/(optional_named_lifetime_projection_copy|optional_receiver_product_return)"
cases="$cases|lifetime/check/(optional_return_single_source_inferred|wrapped_field_region_binding)"
cases="$cases|lifetime/fail/enum_(adt_(tuple_)?payload_local|array_slice_payload)_escape"
cases="$cases|lifetime/fail/(optional_receiver_product_mixed_sources|optional_return_local_escape)"
cases="$cases|lifetime/fail/payload_enum_(tuple_)?local_escape|ownership/check/disjoint_field_method_borrow"
cases="$cases|lifetime/check/(fixed_array_constant_index_lifetime|imported_tuple_field_region_binding)"
cases="$cases|lifetime/check/tuple_(field_region_bindings|named_lifetime_contract)|lifetime/run/tuple_lifetime_positions"
cases="$cases|lifetime/fail/(canonical_tuple_positional_lifetime_path|duplicate_tuple_(field_life_target|lifetime_name))"
cases="$cases|lifetime/fail/(empty_tuple_field_life_target|field_life_meet_shape_mismatch)"
cases="$cases|lifetime/fail/fixed_array_runtime_index_lifetime"
cases="$cases|lifetime/fail/((incomplete|mixed)_tuple_field_life_binding|invalid_tuple_lifetime_path)"
cases="$cases|lifetime/fail/tuple_field_region_(dead_component|shape_mismatch|unknown_target|unnamed_position)"
cases="$cases|lifetime/fail/tuple_(product_lifetime_local_escape|unknown_lifetime_name|unnamed_lifetime_position)"
cases="$cases|lifetime/fail/aggregate_field_write_second_param_requires_life"
cases="$cases|lifetime/fail/(aggregate_helper_call_preserves_life|aggregate_second_param_requires_life)"
cases="$cases|lifetime/fail/(aggregate_unrelated_field_write_preserves_life|copy_struct_with_dead_field_borrow)"
cases="$cases|lifetime/fail/(dangling_region_name|duplicate_region_attribute|duplicate_region_name)"
cases="$cases|lifetime/fail/(empty_field_life_binding|field_life_expression_self_not_allowed)"
cases="$cases|lifetime/fail/(field_life_product_shape_mismatch|field_life_requires_region)"
cases="$cases|lifetime/fail/(field_lifetime_local_escape|field_region_self_binding_rejected)"
cases="$cases|lifetime/fail/(field_region_vector_dead_component|field_region_vector_shape_mismatch)"
cases="$cases|lifetime/fail/(field_sensitive_return_flow_dead_field|implicit_move_receiver_multiple_roots)"
cases="$cases|lifetime/fail/imported_aggregate_second_param_requires_life"
cases="$cases|lifetime/fail/(imported_field_path_contract_dead_field|imported_nominal_lifetime_relation)"
cases="$cases|lifetime/fail/(invalid_aggregate_lifetime_path|known_shape_scalar_binding)"
cases="$cases|lifetime/fail/(lifetime_product_local_escape|missing_field_life_binding)"
cases="$cases|lifetime/fail/(nominal_field_lifetime_relation|receiver_whole_return_mixed_sources)"
cases="$cases|lifetime/fail/(reference_public_region_projection_escape|reference_shape_default_value_escape)"
cases="$cases|lifetime/fail/(reference_shape_missing_ref_slot|region_attribute_invalid_target)"
cases="$cases|lifetime/fail/(region_outlives_short_source|repeated_region_target)"
cases="$cases|lifetime/fail/(return_lifetime_source_path_mismatch|return_lifetime_target_path_mismatch)"
cases="$cases|lifetime/fail/(return_struct_field_local_escape|slice_field_self_binding_rejected)"
cases="$cases|lifetime/fail/(undeclared_field_life_source|undeclared_region_name)"
cases="$cases|lifetime/fail/use_struct_with_dead_field_borrow"
cases="$cases|ownership/check/borrow_store_with_field_lifetime"
cases="$cases|ownership/fail/mutable_struct_ref_field_live_ref"
cases="$cases|lifetime/fail/(return_multiple_slice_sources_need_life|explicit_slice_life_restricts_return_sources)"
cases="$cases|lifetime/fail/(local_slice_escape|shared_slice_parent_write|local_slice_from_local_array_escape)"
cases="$cases|lifetime/fail/borrowed_slice_after_owner_scope"
cases="$cases|lifetime/check/(slice_element_region_field_binding|flat_lifetime_position_shape)"
cases="$cases|lifetime/fail/local_slice_projection_escape|lifetime/run/global_slice_projection"
cases="$cases|constant/run/local_const_block|constant/fail/global_const_(mutable_reference|reference_local_escape)"
cases="$cases|lifetime/check/(field_)?borrow_source_write_then_use|lifetime/check/borrow_source_write_without_use"
cases="$cases|lifetime/check/(canonical_function_life_contract|explicit_multiple_sources_(body|through_local))"
cases="$cases|lifetime/check/(implicit_reference_receiver_priority|return_parameter_reference)"
cases="$cases|lifetime/check/return_(single_source_inferred|through_local_reference)"
cases="$cases|lifetime/check/self_(and_param_sources_explicit|lifetime_return_field_reference)"
cases="$cases|lifetime/fail/(canonical_function_life_source_mismatch|copied_shared_reference_parent_write)"
cases="$cases|lifetime/fail/(direct_call_local_receiver_escape|explicit_empty_lifetime_contract_return)"
cases="$cases|lifetime/fail/(explicit_life_restricts_return_sources|lifetime_meet_local_escape)"
cases="$cases|lifetime/fail/(reborrow_(parameter|parent)_write|return_borrow_of_value_param_slot)"
cases="$cases|lifetime/fail/return_((first|second)_param_requires_life|local_borrow_after_source_write)"
cases="$cases|lifetime/fail/return_multiple_sources(_through_local)?_need_life|lifetime/fail/self_and_param_sources_need_life"
cases="$cases|ownership/check/(explicit_self_reference_receiver|local_infer_binding|mutable_binding_name_suffix)"
cases="$cases|ownership/fail/(pattern_infer_borrow_binding_removed|ref_variable_declaration_removed)"
cases="$cases|lifetime/fail/(legacy_function_life_syntax_rejected|omitted_field_life_target_legacy_syntax)"
cases="$cases|ownership/check/(borrow_reference_basic|move_after_last_ref_use|mutable_reference_parameter)"
cases="$cases|ownership/check/mutable_receiver_(after_call_destination_reborrow|and_parameter_after_last_ref_use)"
cases="$cases|ownership/check/mutable_reference_(after_last_use|call_reborrow|call_result_field_write)"
cases="$cases|ownership/check/mutable_reference_(parameter_after_last_ref_use|requirement_declared)"
cases="$cases|ownership/check/self_mutable_receiver_after_(last_ref|shared_last)_use"
cases="$cases|ownership/fail/(borrow_return_local_escape|immutable_reference_call_result_field_write)"
cases="$cases|ownership/fail/(default_nominal_requires_move|init_(exclusive_alias|live_field_borrow|shared_parameter))"
cases="$cases|ownership/fail/(move_before_ref_last_use|self_mutable_receiver_live_ref)"
cases="$cases|ownership/fail/mutable_receiver_(and_parameter_(arg|self)_live_ref|conflicts_with_live_shared)"
cases="$cases|ownership/fail/mutable_receiver_(loop_)?live_borrow"
cases="$cases|ownership/fail/mutable_reference_(argument_live_ref|binding_use_after_move|blocks_source_access)"
cases="$cases|ownership/fail/mutable_reference_(conflicts_with_live_shared|duplicate_call_argument)"
cases="$cases|ownership/fail/mutable_reference_(parameter_live_ref|requirement_not_declared)"
cases="$cases|control_flow/check/for_in_mutable_binding|control_flow/fail/for_in_many_pointer_not_iterable"
cases="$cases|aggregate/check/tuple_literal|aggregate/fail/single_element_tuple_expr"
cases="$cases|constant/fail/(global|local)_const_destructure"
cases="$cases|type/fail/(single_element_tuple_type|void_type_requires_void_keyword)"
cases="$cases|control_flow/check/patterns_and_loops"
cases="$cases|control_flow/check/optional_(and_coalesce|while_payload)"
cases="$cases|control_flow/run/(optional_while_struct_payload|compound_condition_pattern_binding)"
cases="$cases|control_flow/fail/coalesce_(left_not_optional|type_mismatch)"
cases="$cases|control_flow/fail/optional_(pattern_requires_optional|some_keyword_pattern_removed)"
cases="$cases|control_flow/fail/optional_tuple_nested_payload_pattern"
cases="$cases|type/fail/some_receiver_type_mismatch|syntax/check/some_identifier"
cases="$cases|control_flow/fail/tuple_pattern_(arity_mismatch|in_is_expr)"
cases="$cases|control_flow/(check|run)/tuple_pattern_unified"
cases="$cases|ownership/check/((infer_)?borrow_binding_local|ref_binding_(typed|destructure))"
cases="$cases|ownership/check/(destructure_borrow_binding|ref_bang_binding_mode)"
cases="$cases|ownership/fail/(borrow_binding_ref_source|ref_inferred_mutable_element)"
cases="$cases|ownership/fail/(mutable_borrow_binding_immutable_source|ref_immutable_binding_mutable_source)"
cases="$cases|control_flow/fail/destructure_(binding_type_required|duplicate_binding)"
cases="$cases|control_flow/fail/global_destructure_not_supported"
cases="$cases|lifetime/fail/tuple_index_(must_be_constant|out_of_bounds)"
cases="$cases|nominal/fail/(unknown_dot_prefix_variant|enum_case_payload_pattern_requires_payload)"
cases="$cases|nominal/run/enum_comptime_(discriminant|forward|integer_width)"
cases="$cases|nominal/fail/enum_comptime_(cycle|implicit_cycle|mutual_cycle|duplicate|failure|range|type)"
cases="$cases|nominal/fail/enum_comptime_(implicit_range|uint64_overflow|unsigned_to_signed)"
cases="$cases|nominal/fail/enum_(case_value_member|discriminant_out_of_range|duplicate_discriminant)"
cases="$cases|nominal/fail/enum_(cases_require_comma_before_members|underlying_type_not_integer)"
cases="$cases|nominal/check/(enum_variant_constructor|enum_variants|payload_enum_discriminants)"
cases="$cases|nominal/check/(enum_adt_variants|generic_enum_variant_constructor)"
cases="$cases|ownership/run/payload_enum_drop|lifetime/fail/generic_outlives_product_binding"
cases="$cases|constant/run/global_const_(enum_import|enum_payload_conversion|variant_drop)"
cases="$cases|nominal/run/payload_enum_discriminant_conversion"
cases="$cases|nominal/fail/enum_variant_(constructor_payload_type_mismatch|or_pattern_binding_mismatch)"
cases="$cases|nominal/fail/enum_variant_pattern_payload_type_mismatch"
cases="$cases|nominal/fail/payload_enum_((constructor|pattern)_type_mismatch|duplicate_discriminant|underlying_type)"
cases="$cases|nominal/fail/recursive_(enum_payload|payload_enum)"
cases="$cases|control_flow/check/(variant_switch|payload_enum_exhaustive_switch)"
cases="$cases|control_flow/fail/payload_enum_non_exhaustive_switch"
cases="$cases|control_flow/fail/switch_alternative_(names|modes|types|borrow)"
cases="$cases|control_flow/run/switch_alternative_bindings"
cases="$cases|ownership/check/(optional_payload_borrow_pattern|payload_enum_borrow_pattern|ref_binding_pattern)"
cases="$cases|import/check/local_value_shadows_module|ownership/check/default_nominal_copy"
cases="$cases|constant/run/global_const_enum_equality|ownership/check/enum_default_copyable"
cases="$cases|nominal/check/(struct_default_constructor(_field_defaults)?|type_identifier_field)"
cases="$cases|nominal/fail/struct_default_constructor_(duplicate_field|field_type_mismatch|missing_field)"
cases="$cases|nominal/fail/struct_default_constructor_(positional_arg|unknown_field)"
cases="$cases|nominal/check/(custom_init_constructor|explicit_self_init)"
cases="$cases|nominal/run/named_init_constructor"
cases="$cases|lifetime/check/init_lifetime_paths|lifetime/fail/init_lifetime_target_path_mismatch"
cases="$cases|nominal/fail/custom_init_constructor_arity_mismatch"
cases="$cases|nominal/fail/named_init_(not_unnamed_constructor|function_name_conflict)"
cases="$cases|function/check/(default_parameter_overload_by_type|overload_member_access_argument)"
cases="$cases|function/fail/(ambiguous_call_overload|default_parameter_overload_ambiguous)"
cases="$cases|function/fail/empty_array(_nested)?_overload_ambiguous"
cases="$cases|function/run/optional_overload_preference|generic/run/generic_member_overload_receiver"
cases="$cases|import/check/(public_alias_reexport|repeated_wildcard_overloads)(_leaf|_mid)?"
cases="$cases|import/fail/(private_alias_not_reexported|public_alias_private_overload)"
cases="$cases|function/check/default_parameter_(constructor_named_arg|explicit_arg)"
cases="$cases|function/run/(named_argument_equals|default_parameter_(call|expression|named_reorder|named_skip))"
cases="$cases|function/fail/named_argument_(colon_removed|duplicate|positional_after_named|type_mismatch|unknown)"
cases="$cases|function/fail/default_parameter_(required_missing|positional_no_skip|type_mismatch)"
cases="$cases|function/run/reference_return_receiver_method"
cases="$cases|function/run/member_field_method_same_name|ownership/fail/explicit_self_parameter_not_first"
cases="$cases|ownership/check/(movable_nominal_explicit_move|copyable_default_movable)"
cases="$cases|ownership/check/forget_movable_without_runtime_drop"
cases="$cases|ownership/check/(explicit_self_move_receiver|self_move_receiver)"
cases="$cases|ownership/fail/(copyable_explicit_move_use_after|copyable_requires_movable)"
cases="$cases|ownership/fail/movable_field_requires_movable"
cases="$cases|ownership/fail/(explicit_self_move_receiver_use_after|self_move_receiver_use_after)"
cases="$cases|ownership/fail/(movable_trait_does_not_imply_copyable|ownership_non_movable_field_transfer)"
cases="$cases|ownership/fail/(non_movable_explicit_move|non_movable_value_transfer)"
cases="$cases|type/fail/(forget_requires_movable|forget_requires_unsafe_context|drop_requires_unsafe_context)"
cases="$cases|import/check/public_named_init_visibility"
cases="$cases|ownership/check/(forget_owner|optional_owner_explicit_move|ownership_explicit_move)"
cases="$cases|ownership/fail/(copy_struct_owner_field|forget_use_after_move|owner_pointer_null_compare)"
cases="$cases|ownership/fail/owner_(borrow_external_store|default_init_borrow_escape)"
cases="$cases|ownership/fail/optional_owner_(call_arg|field_requires_movable|implicit_copy)"
cases="$cases|ownership/fail/(optional_payload|payload_enum)_value_binding_requires_borrow"
cases="$cases|ownership/fail/ownership_field_(move_from_deinit|move_from_reference|use_after_move)"
cases="$cases|ownership/fail/ownership_implicit_(call_arg|local|return)_move"
cases="$cases|ownership/fail/ownership_(nested_field_move_from_deinit|parent_use_after_field_move|use_after_move)"
cases="$cases|ownership/run/(box_ref_borrows_pointee|ownership_field_move_reinit)"
cases="$cases|type/fail/(box_nested_handle|dealloc_receiver_type_mismatch|dealloc_requires_unsafe_context)"
cases="$cases|type/fail/intrinsic_not_dot_member"
cases="$cases|ownership/check/drop_(block_scope|deinit_move|deinit_param|return_scope)_cleanup"
cases="$cases|ownership/check/explicit_drop_trivial"
cases="$cases|ownership/fail/(copy_type_has_deinit|deinit_requires_movable|deinit_use_after_move|drop_use_after_move)"
cases="$cases|ownership/fail/payload_enum_implicit_copy_requires_copyable"
cases="$cases|ownership/run/(default_constructor_local_drop|drop_local_init_call|explicit_drop_empty_deinit)"
cases="$cases|ownership/run/ownership_(field|nested_field)_move"
cases="$cases|constant/run/global_const_(partial_drop|drop_order)"
cases="$cases|ownership/check/(explicit_self_receiver|self_mutable_receiver|self_ref_receiver_keeps_owner)"
cases="$cases|nominal/fail/recursive_struct_field|ownership/fail/copyable_field_requires_copyable"
cases="$cases|package/check/(source_dependency_base/base|tail_cross_module_lib/tail_cross_module_lib)"
cases="$cases|package/check/public_api_exported_alias_(lib/(internal|lib)|app/main)"
cases="$cases|package/run/tail_cross_module_app/main"
cases="$cases|package/fail/(cross_package_file_app|dependency_cycle_a|directory_module_bare)/main"
cases="$cases|package/fail/directory_module_(entry_file|file|foreign_boundary|library_path)"
cases="$cases|package/fail/package_info_(duplicate|multiple)|package/fail/public_api_unexported_type/main"
cases="$cases|comptime/check/comptime_identifier_names"
cases="$cases|comptime/run/(inactive_branch_assert|local_eval|top_level_local_statement|top_level_scope)"
cases="$cases|comptime/fail/(inactive_branch_type_error|top_level_assert|top_level_const_hidden)"
cases="$cases|control_flow/fail/guard_else_must_exit"
cases="$cases|control_flow/fail/(for_in_range_bound_type_mismatch|compound_assignment_requires_numeric)"
cases="$cases|control_flow/fail/(unary_negate_requires_numeric|bitwise_not_requires_integer)"
cases="$cases|runtime/run/(unsigned_integer_widening|float16_builtin|destroy_intrinsic)"
cases="$cases|type/fail/destroy_(receiver_type_mismatch|requires_unsafe_context)"
cases="$cases|comptime/check/(comptime_(dependency|forward)_const_import)"
cases="$cases|comptime/check/(const_generic_function_binding|default_constructor_enum_const)"
cases="$cases|comptime/fail/inactive_branch_syntax_error|comptime/run/unselected_local_statements"
cases="$cases|constant/check/global_const_call_initializer|constant/fail/local_const_generic_runtime"
cases="$cases|constant/run/(comptime_block_generic|const_value_consumers)"
cases="$cases|constant/run/const_array_(generic_local|nested_dependency|type_argument)"
cases="$cases|constant/run/global_const_(aggregate_drop|call_initializer|float_bits)"
cases="$cases|constant/run/local_const_generic(_(aggregate|argument|array|closed|state|type))?"
cases="$cases|control_flow/check/(guard_reference_optional_payload|operators_and_compound_assignment)"
cases="$cases|control_flow/fail/(partial_type_pattern_mismatch|switch_alternative_missing)"
cases="$cases|control_flow/run/(index_evaluation|payload_pattern_conditions)"
cases="$cases|coroutine/fail/(async_task_block_removed|async_task_call_removed|new_async_task_removed)"
cases="$cases|coroutine/fail/sync_(block|domain_function|function)_removed"
cases="$cases|entry/fail/(empty_role|multiple_roles|unknown_role)|function/check/tail_expr_and_postfix"
cases="$cases|function/fail/(call_arity_mismatch|inline_attribute_mode)"
cases="$cases|function/fail/(legacy_lambda_syntax_removed|plain_expr_statement)"
cases="$cases|function/check/lambda_(capture_modes|fn_mutable_capture_parameter_requirement)"
cases="$cases|function/check/lambda_fn_(borrow_binding_capture|capture|explicit_capture)"
cases="$cases|function/fail/lambda_(capture_duplicate_alias|capture_param_name_conflict|implicit_capture_is_immutable)"
cases="$cases|function/fail/lambda_fn_mutable_capture_(live_ref|requirement_not_declared)"
cases="$cases|function/fail/lambda_fn_return_(capture|explicit_ref_capture|local|snapshot_capture)_escape"
cases="$cases|function/run/lambda_fn_(capture|enum_capture|explicit_and_implicit_capture|explicit_borrow_capture)"
cases="$cases|function/run/lambda_fn_(explicit_mutable_borrow_slot_capture|implicit_owner_reference_capture)"
cases="$cases|function/run/lambda_fn_(inferred_mutable_capture|mutable_capture|mutable_reference_explicit_capture)"
cases="$cases|function/run/lambda_fn_(mutable_reference_reborrow_capture|raw_pointer_capture_value)"
cases="$cases|function/run/lambda_fn_(scalar_reference_capture|struct_capture|param_call_lifetime)"
cases="$cases|constant/run/(global_const_closure|global_const_closure_drop|local_const_generic_closure)"
cases="$cases|function/run/fnonce_capture_move"
cases="$cases|constant/run/global_const_closure_generic|function/run/closure_generic_instances"
cases="$cases|constant/fail/global_const_bodyless_call"
cases="$cases|constant/fail/global_const_closure_(escape|external)"
cases="$cases|function/run/lambda_fn_owned_(aggregate_escape|capture|owner_capture|owner_capture_move_drop)"
cases="$cases|function/run/lambda_fn_owned_(owner_ref_callable_borrow|ref)"
cases="$cases|function/run/lambda_fn_owner_capture"
cases="$cases|function/fail/lambda_(fn_owned_owner_capture_use_after_move|capture_drop_keeps_borrow_live)"
cases="$cases|function/run/(brace_closure|lambda_fn_owned_borrow_local|trailing_closure)"
cases="$cases|function/fail/lambda_fn_(owned_)?inner_scope_capture_escape"
cases="$cases|function/fail/lambda_(fn_owned_implicit_ref_capture_escape|implicit_copyable_capture_escape)"
cases="$cases|function/fail/lambda_fn_return_(array|field_capture|holder_capture|optional|tuple)_escape"
cases="$cases|generic/run/function_result_expected_inference|lifetime/check/callable_field_region_bindings"
cases="$cases|lifetime/check/(type_context_matrix|returned_fn_named_lifetime_contract)"
cases="$cases|lifetime/fail/returned_fn_named_lifetime_contract_mismatch"
cases="$cases|lifetime/fail/callable_field_(capture_is_separate|duplicate_life_target|empty_life_target)"
cases="$cases|lifetime/fail/callable_field_(incomplete_life_binding|life_shape_mismatch|lifetime_names_required)"
cases="$cases|lifetime/fail/callable_field_(mixed_life_binding|positional_incomplete_life_binding)"
cases="$cases|lifetime/fail/callable_field_(unknown_life_target|unnamed_lifetime_position)"
cases="$cases|function/fail/lambda_capture_(initializer_removed|requires_name|type_removed)"
cases="$cases|function/fail/member_function_value_requires_expected_fn"
cases="$cases|function/run/(empty_array_call_context|large_enum_(array_copy|by_value)|side_effect_base_evaluated_once)"
cases="$cases|import/check/import_star_alias_parent(_reexport|/leaf)?"
cases="$cases|import/check/(public_const_(dep|import)|public_member_visibility|visibility_dep)"
cases="$cases|import/fail/(core_package_user_import|std_internal_file_import)"
cases="$cases|import/fail/escaped_identifier_(enum_case|enum_variant|field_name|function_name)"
cases="$cases|import/fail/private_(field_set|struct_default_constructor_field_visibility)"
cases="$cases|import/fail/private_(field|method|named_init|static_method|type)_visibility"
cases="$cases|lang_package/fail/lang_dependency_not_found/main|nominal/check/(declarations|static_members_and_traits)"
cases="$cases|ownership/fail/mutable_trait_reference_conflicts_with_live_shared"
cases="$cases|package/check/(payload_enum_lib/lib|source_const_generic_lib/cg|std/main)"
cases="$cases|package/check/source_dependency_util/(extra|internal|util)"
cases="$cases|package/(check|run)/(source_const_generic_app|source_dependency_app)/main"
cases="$cases|package/fail/(non_root_public_app|private_package_api_app)/main"
cases="$cases|package/run/payload_enum_app/main"
cases="$cases|runtime/run/(array_drop_elements|default_parameter_non_trailing|global_duplicate_symbol_names)"
cases="$cases|runtime/run/(ptr_intrinsic_sources|tail_call_local_borrow|std_assert_(location|message))"
cases="$cases|syntax/check/(ref_contextual_keyword|unique_is_identifier)"
cases="$cases|syntax/fail/(lang_expression_not_expanded|public_get_modifier|unique_attribute_removed)"
cases="$cases|type/check/(builtin_handle_names|mutable_place_intrinsics)"
cases="$cases|type/check/(option_type_sugar|postfix_and_implicit_ops|void_type)"
cases="$cases|type/check/where_(box_option|ref_wildcard)_pattern"
cases="$cases|type/fail/(cstring_type_removed|errorable_type_spacing)"
cases="$cases|type/fail/(implicit_call_arity_mismatch|many_pointer_type_removed)"
cases="$cases|type/fail/(multiple_handle_type|postfix_spacing|ref_nested_handle)"
cases="$cases|type/fail/(self_attribute_invalid_mode|where_not_option_pattern_mismatch)"
cases="$cases|lifetime/fail/raw_pointer_(regionable_)?storage_policy_required"
cases="$cases|type/fail/wildcard_slice_sugar_pattern"
cases="$cases|nominal/check/struct_layout_options|nominal/fail/struct_align_not_power_of_two"
cases="$cases|runtime/run/struct_layout_options|constant/run/global_const_enum_result"
cases="$cases|generic/check/conditional_sendable_extension|generic/fail/conditional_sendable_extension_unsatisfied"
cases="$cases|coroutine/check/sendable_(non_movable_owner|unsafe_conformance)"
cases="$cases|coroutine/fail/sendable_(aggregate_field_unsatisfied|non_movable_direct_transfer|raw_pointer_unsatisfied)"
cases="$cases|coroutine/fail/sendable_(structural_type_unsatisfied|sync_owned_fn)|coroutine/fail/unsafe_extension_non_sendable"
work="$(mktemp -d "$BUILD_DIR/stages.XXXXXXXX")"
# 一次编译整个表达式，避免 Bash 为每个原语言用例重复编译。保留调用者指定的清单限制。
if [ -n "${TEST_LIST:-}" ]; then
  TEST_ROOT=test/lang TEST_FILTER="/($cases)[.]jiang$" bash script/test.sh
else
  find test/lang -type f -name '*.jiang' | LC_ALL=C grep -E "/($cases)[.]jiang$" > "$work/original.txt"
  TEST_ROOT=test/lang TEST_LIST="$work/original.txt" TEST_FILTER= bash script/test.sh
fi

# 仅请求签名或 caller 的函数体时，被调函数体中的错误不能提前触发。
cat > "$work/demand.jiang" <<'EOF'
Int caller() { invalid(42) }
Int invalid(Int x) { missing }
EOF
"$JIANGC" --dump-signatures -o "$work/signatures" "$work/demand.jiang"
grep -q '#core.func.signature<@caller,' "$work/signatures"
grep -q '#core.func.signature<@invalid,' "$work/signatures"
test "$(wc -l < "$work/signatures")" -eq 2
"$JIANGC" --function caller --check "$work/demand.jiang"
"$JIANGC" --dump-llvm --function caller -o "$work/caller" "$work/demand.jiang"
test "$(grep -c 'llvm.func(' "$work/caller")" -eq 1
grep -q 'llvm.call(.*@invalid,' "$work/caller"
if "$JIANGC" --check "$work/demand.jiang" 2>"$work/bad-body"; then exit 1; fi
grep -qx unresolved_value "$work/bad-body"
if "$JIANGC" --function missing --dump-signatures "$work/demand.jiang" 2>"$work/no-function"; then exit 1; fi
grep -qx unknown_function "$work/no-function"
if "$JIANGC" --function caller -o "$work/partial" "$work/demand.jiang" 2>"$work/partial.err"; then exit 1; fi
test ! -e "$work/partial"

# 从入口文件选择跨模块函数。符号归属、私有访问和编辑后重新校验均跨真实文件验证。
modules=test/rebuild/run/module_calls.jiang
"$JIANGC" --dump-signatures -o "$work/modules.sig" "$modules"
test "$(grep -c '::@value,' "$work/modules.sig")" -eq 2
"$JIANGC" --function api.left.value --dump-core -o "$work/left.body" "$modules"
grep -Fq 'core.func.call(' "$work/left.body"
test "$(grep -c 'core.func.func(' "$work/left.body")" -eq 1
if "$JIANGC" --function api.left.hidden --check "$modules" 2>"$work/private"; then exit 1; fi
grep -qx private_access "$work/private"
mkdir -p "$work/module"
dep="$work/module/dep.jiang"
caller="$work/module/main.jiang"
printf '%s\n' 'alias lib = import "dep.jiang";' 'Int main() { lib.inc(41) }' > "$caller"
printf '%s\n' 'public Int inc(Int n) { n + 1 }' > "$dep"
"$JIANGC" --check "$caller"
cp "$dep" "$work/source.copy"
ln -s "$dep" "$work/alias.jiang"
if "$JIANGC" --emit-llvm -o "$work/alias.jiang" "$caller" 2>"$work/overwrite"; then exit 1; fi
grep -qx 'input and output paths must differ' "$work/overwrite"
cmp "$dep" "$work/source.copy"
printf '%s\n' 'public Int inc(Int n, Int m) { n + m }' > "$dep"
if "$JIANGC" -o "$work/stale" "$caller" 2>"$work/changed"; then exit 1; fi
grep -qx call_arity_mismatch "$work/changed"
grep -Fq 'main.jiang:2:' "$work/changed"
test ! -e "$work/stale"
printf '%s\n' 'public Int inc(Bool flag) { if flag { 42 } else { 0 } }' > "$dep"
if "$JIANGC" --check --function main "$caller" 2>"$work/type-change"; then exit 1; fi
grep -qx call_arg_type_mismatch "$work/type-change"
grep -Fq 'main.jiang:2:' "$work/type-change"
printf '%s\n' 'public Int inc(Int n) { missing }' > "$dep"
"$JIANGC" --check --function main "$caller"
if "$JIANGC" --check "$caller" 2>"$work/body.err"; then exit 1; fi
grep -Fq 'dep.jiang:1:' "$work/body.err"
grep -qx unresolved_value "$work/body.err"
printf '%s\n' 'public Int inc(Int n) { n + 1' > "$dep"
if "$JIANGC" --check "$caller" 2>"$work/parse.err"; then exit 1; fi
grep -Fq 'dep.jiang:' "$work/parse.err"
cp "$work/source.copy" "$dep"
"$JIANGC" --check "$caller"

# 目录模块和普通包均按实际目录区分。配置编辑后检查入口、可见性、符号链接与输出保护。
pkg="$work/pkg"
mkdir -p "$pkg/library" "$pkg/nested"
printf '%s\n' '#package { type = .bin; root = "main.jiang"; dependencies { api = "library"; } }' > "$pkg/package.jiang"
printf '%s\n' '#package { type = .lib; root = "lib.jiang"; }' > "$pkg/library/package.jiang"
printf '%s\n' 'public Int result() { 42 }' > "$pkg/library/lib.jiang"
printf '%s\n' 'import api;' 'Int main() { api.result() }' > "$pkg/main.jiang"
"$JIANGC" --function api.result --dump-core -o "$work/api.core" "$pkg"
grep -Fq 'bits(42)' "$work/api.core"
cp "$pkg/library/package.jiang" "$work/dependency.copy"
if "$JIANGC" --emit-llvm -o "$pkg/library/package.jiang" "$pkg" 2>"$work/pkg.overwrite"; then exit 1; fi
grep -qx 'input and output paths must differ' "$work/pkg.overwrite"
cmp "$pkg/library/package.jiang" "$work/dependency.copy"
printf '%s\n' '#package { type = .lib; root = "replacement.jiang"; }' > "$pkg/library/package.jiang"
printf '%s\n' 'Int result() { 7 }' > "$pkg/library/replacement.jiang"
if "$JIANGC" --check "$pkg" 2>"$work/api.err"; then exit 1; fi
grep -qx private_access "$work/api.err"
ln -s "$pkg/library/lib.jiang" "$pkg/nested/link.jiang"
printf '%s\n' 'import "nested/link.jiang";' 'Int main() { 0 }' > "$pkg/main.jiang"
if "$JIANGC" --check "$pkg" 2>"$work/boundary.err"; then exit 1; fi
grep -qx cross_package_file_import "$work/boundary.err"
printf '%s\n' '#package { root = "nested/link.jiang"; }' > "$pkg/package.jiang"
if "$JIANGC" --check "$pkg" 2>"$work/root.err"; then exit 1; fi
grep -qx package_root_invalid "$work/root.err"
printf '%s\n' '#package { root = "main.jiang"; dependencies { wrong = 55; } }' > "$pkg/package.jiang"
if "$JIANGC" --check "$pkg" 2>"$work/config.err"; then exit 1; fi
grep -qx field_initializer_type_mismatch "$work/config.err"
printf '%s\n' '#package { root = "main.jiang"; dependencies { unused = "."; } }' > "$pkg/package.jiang"
printf '%s\n' 'Int main() { 0 }' > "$pkg/main.jiang"
if "$JIANGC" --check "$pkg" 2>"$work/pkg-cycle.err"; then exit 1; fi
grep -qx package_dependency_cycle "$work/pkg-cycle.err"

# 配置始终校验，只有选中的包入口会参与解析。签名查询也仅构造选路所需的函数体。
mkdir -p "$pkg/broken"
cat > "$pkg/package.jiang" <<'EOF'
#package { root = "main.jiang"; dependencies { good = "library"; bad = "broken"; } }
EOF
printf '%s\n' '#package { root = "lib.jiang"; }' > "$pkg/library/package.jiang"
cp "$pkg/library/package.jiang" "$pkg/broken/package.jiang"
printf '%s\n' 'public Int wrong() {' > "$pkg/broken/lib.jiang"
cat > "$pkg/main.jiang" <<'EOF'
alias provider = if (enabled()) { import good } else { import bad };
Int unused() { unknown }
Int main() { provider.result() }
EOF
cp "$pkg/main.jiang" "$work/conditional"
printf '%s\n' 'Bool enabled() { true }' >> "$pkg/main.jiang"
"$JIANGC" --dump-signatures -o "$work/chosen" "$pkg"
grep -Fq '::@result,' "$work/chosen"
test "$(grep -c '^#core.func.signature' "$work/chosen")" -eq 4
"$JIANGC" --function provider.result --dump-llvm -o "$work/chosen.llvm" "$pkg"
if grep -Eq 'module_candidate|jiang.sema.namespace' "$work/chosen.llvm"; then exit 1; fi
cp "$work/conditional" "$pkg/main.jiang"
printf '%s\n' 'Bool enabled() { false }' >> "$pkg/main.jiang"
if "$JIANGC" --dump-signatures "$pkg" 2>"$work/choice.err"; then exit 1; fi
grep -Fq 'broken/lib.jiang:' "$work/choice.err"

# 求值只在请求时展开函数体。已跳过的调用不应在编译期执行，也不能出现在物化后的主函数中。
cat > "$work/const-demand.jiang" <<'EOF'
const Int answer = if true { 42 } else { broken() };
const Int unused = 1 / 0;
Int broken() { missing }
Int main() { answer }
EOF
"$JIANGC" --dump-signatures -o "$work/const-signatures" "$work/const-demand.jiang"
"$JIANGC" --function main --dump-core -o "$work/const-main" "$work/const-demand.jiang"
grep -Fq 'bits(42)' "$work/const-main"
if grep -Eq 'core.func.call|core.cf.|core.mem.' "$work/const-main"; then exit 1; fi
"$JIANGC" --emit-llvm -o "$work/const.ll" test/rebuild/run/const_mutable.jiang
grep -Eq 'ret i(32|64) 42$' "$work/const.ll"
if grep -Eq ' = alloca | = phi |  br ' "$work/const.ll"; then exit 1; fi
if "$JIANGC" -o "$work/bad-const" test/rebuild/fail/const_assert.jiang 2>"$work/const.err"; then exit 1; fi
grep -qx comptime_assertion_failed "$work/const.err"
grep -Eq 'const_assert.jiang:5:[0-9]+' "$work/const.err"
test ! -e "$work/bad-const"

# 同一模板的未用实参可共享实现。参与运算、改变调用目标或布局的实参仍须区分。
sharing="$work/sharing"
mkdir -p "$sharing/library"
printf '%s\n' '#package { type = .bin; root = "main.jiang"; dependencies { api = "library"; } }' > "$sharing/package.jiang"
printf '%s\n' '#package { type = .lib; root = "lib.jiang"; }' > "$sharing/library/package.jiang"
cat > "$sharing/library/lib.jiang" <<'EOF'
public Int sum<N: const Int, M: const Int>(Int x) { x + N }
public Int dependent<N: const Int>() { sum<N, 5>(0) }
public Int width<T>() { T$.size() }
public Int unused<T>(Int x) { x + 1 }
EOF
cat > "$sharing/main.jiang" <<'EOF'
import api;
Int main() {
    Int a = api.sum<1, 0>(api.sum<1, 1>(api.sum<2, 1>(0)));
    Int b = api.dependent<3>() + api.dependent<4>();
    Int c = api.width<UInt8>() + api.width<UInt32>();
    Int d = api.unused<UInt8>(api.unused<UInt32>(24));
    a + b + c + d
}
EOF
"$JIANGC" --dump-core -o "$work/sharing.core" "$sharing"
test "$(grep -c '^core.func.func(' "$work/sharing.core")" -eq 12
"$JIANGC" --emit-llvm -o "$work/sharing.ll" "$sharing"
test "$(grep -c '^define internal ' "$work/sharing.ll")" -eq 10
"$JIANGC" -o "$work/shared" "$sharing"
status=0
"$work/shared" || status=$?
test "$status" -eq 42

# 抽象借用位置和析构义务在绑定后同时消失，两个语义实例可以共享一个运行期定义。
delayed=test/rebuild/run/specialization_delayed.jiang
"$JIANGC" --dump-core -o "$work/delayed.core" "$delayed"
for name in keep dispose; do
    test "$(grep -c "^core.func.func().*@$name::@instance" "$work/delayed.core")" -eq 2
done
"$JIANGC" --emit-llvm -o "$work/delayed.ll" "$delayed"
test "$(grep -Ec '^define internal .* @\.jiang\.f[0-9]+[(]' "$work/delayed.ll")" -eq 3
test "$(grep -Ec 'call .* @\.jiang\.f[0-9]+[(]' "$work/delayed.ll")" -eq 5

# 完整转储保留四个语义实例。运行期合并 sum，add 的常量参与计算，保留两份。
shared_receiver=test/rebuild/run/specialization_shared_receiver.jiang
"$JIANGC" --dump-core -o "$work/receiver.core" "$shared_receiver"
for name in sum add; do
    test "$(grep -c "^core.func.func().*@$name::@instance" "$work/receiver.core")" -eq 2
done
"$JIANGC" --emit-llvm -o "$work/receiver.ll" "$shared_receiver"
test "$(grep -c '^define internal ' "$work/receiver.ll")" -eq 4

# 类型实参只参与布局或完全未使用时，无需复制该类型的借用和清理逻辑。
cat > "$work/usage.jiang" <<'EOF'
Int unused<T>() { 1 }
Int layout<T>() { T$.size() }
Int deferred<T>() { comptime { T$.size() } }
Int main() {
    Int a = unused<Int[]>() + unused<Int[]&>() + unused<Int^>() + unused<Int&>();
    Int b = layout<Int&>() + layout<Int^>() + layout<Int[]&>();
    Int c = deferred<Int&>() + deferred<Int^>() + deferred<Int[]&>();
    assert(a == 4 && b == 4 * Int$.size() && b == c);
    42
}
EOF
"$JIANGC" --emit-llvm -o "$work/usage.ll" "$work/usage.jiang"
test "$(grep -c '^define internal i64 ' "$work/usage.ll")" -eq 6
"$JIANGC" -o "$work/usage" "$work/usage.jiang"
status=0
"$work/usage" || status=$?
test "$status" -eq 42
echo 'Int size<T>() { T$.size() } Int main() { size<Int[]>() }' > "$work/unsized.jiang"
if "$JIANGC" --check "$work/unsized.jiang" 2>"$work/unsized.err"; then exit 1; fi
grep -qx generic_constraint_not_satisfied "$work/unsized.err"

# 跨模块默认值在声明处检查。编译期和运行期共用带哨兵的字符串、最小负数和空可选值。
mkdir -p "$work/defaults"
cat > "$work/defaults/values.jiang" <<'EOF'
public Int read(UInt8[:0]& bytes = "*", Int8 offset = -128, Int? item = null) {
    assert(item == null);
    assert(Int(offset) == -128);
    Int(bytes[0])
}
EOF
cat > "$work/defaults/main.jiang" <<'EOF'
alias values = import "./values.jiang";
const Int folded = values.read();
Int main() {
    assert(folded == 42);
    assert(values.read("#") == 35);
    values.read()
}
EOF
"$JIANGC" -o "$work/defaults/run" "$work/defaults/main.jiang"
status=0
"$work/defaults/run" || status=$?
test "$status" -eq 42

# 同一字段声明混合字面量和延迟表达式。覆盖 z 不改变其余默认值的顺序和名称查找范围。
cat >> "$work/defaults/values.jiang" <<'EOF'
Int base() { 40 }
public struct Data { public Int x = -2, y = base(), z = 3, w = 2 * 4; }
EOF
cat > "$work/defaults/fields.jiang" <<'EOF'
alias values = import "./values.jiang";
Int base() { 10 }
Int main() {
    _ d = values.Data(z = 2);
    assert(d.x == -2 && d.w == 8);
    d.y + d.z
}
EOF
"$JIANGC" -o "$work/defaults/fields" "$work/defaults/fields.jiang"
status=0
"$work/defaults/fields" || status=$?
test "$status" -eq 42
echo 'struct S { Bool flag = 42; } Int main() { _ s = S(); 0 }' > "$work/defaults/bad.jiang"
if "$JIANGC" --check "$work/defaults/bad.jiang" 2>"$work/defaults/bad.err"; then exit 1; fi
grep -qx field_initializer_type_mismatch "$work/defaults/bad.err"
grep -q 'bad.jiang:1:24$' "$work/defaults/bad.err"

# 一元组契约名可绑定引用本身。类型和借用位置与元素相同，不允许局部借用逃逸。
cat > "$work/single_field.jiang" <<'EOF'
@region(a)
struct View { @life(x: a) ((Int& x)) item; }
View wrap(Int& input) { View(item = input) }
Int main() {
    Int n = 42;
    View v = wrap(n$.ref());
    v.item$.get()
}
EOF
"$JIANGC" -o "$work/single_field" "$work/single_field.jiang"
status=0
"$work/single_field" || status=$?
test "$status" -eq 42
cat > "$work/escape_field.jiang" <<'EOF'
@region(a)
struct View { @life(x: a) (Int& x) item; }
@life()
View bad() {
    Int local = 42;
    return View(item = local$.ref());
}
EOF
if "$JIANGC" --check "$work/escape_field.jiang" 2>"$work/escape_field.err"; then exit 1; fi
grep -qx borrowed_value_escape "$work/escape_field.err"
echo '@region(a) struct S { @life(x: a) (Int& x)? item; }' > "$work/optional_field.jiang"
if "$JIANGC" --check "$work/optional_field.jiang" 2>"$work/optional_field.err"; then exit 1; fi
grep -qx structured_field_life_binding_required "$work/optional_field.err"

# 匿名括号不增加载荷层级，带契约名的元组作为一个实参传递。
cat > "$work/variant.jiang" <<'EOF'
enum [Int8] Entry: Copyable { empty = -128, pair(((Int, Int))), single((Int, Int) p) = 127 }
Int value(Entry e) {
    switch e {
        .empty => 0,
        .pair(a, b) => a + b,
        .single(p) => p[0] + p[1]
    }
}
const Int first = value(.pair(20, 1));
Int main() {
    assert(Int(Entry.empty) == -128);
    assert(Int(Entry.pair(0, 1)) == -127);
    first + value(.single((19, 2)))
}
EOF
"$JIANGC" -o "$work/variant" "$work/variant.jiang"
status=0
"$work/variant" || status=$?
test "$status" -eq 42
echo 'enum Bad { item(Int[], Int) }' > "$work/bare_slice.jiang"
if "$JIANGC" --check "$work/bare_slice.jiang" 2>"$work/bare_slice.err"; then exit 1; fi
grep -qx slice_value_value_type "$work/bare_slice.err"
echo 'enum Bad { item(Int@Int) }' >"$work/result_payload.jiang"
if "$JIANGC" --check "$work/result_payload.jiang" 2>"$work/result_payload.err"; then exit 1; fi
grep -qx result_type_not_return "$work/result_payload.err"

# 同一模式按形参区分类型名和常量名。
for arg in 'Missing, 1' 'Int, missing'; do
    cat > "$work/pattern.jiang" <<EOF
struct Tag<T, N: const T> { T v; }
@where(T == Tag<$arg>)
Int read<T>() { 42 }
Int main() { 42 }
EOF
    if "$JIANGC" --check "$work/pattern.jiang" 2>"$work/pattern.err"; then exit 1; fi
    if [[ $arg == Missing* ]]; then
        grep -qx unresolved_type "$work/pattern.err"
    else
        grep -qx unresolved_value "$work/pattern.err"
    fi
done

# 语义检查和方言转储不引入断言运行库。只有发射可达断言时才占用 dprintf。
echo 'extern [C] Int dprintf(Int n); Int main() { assert(true); 42 }' > "$work/assert_link.jiang"
"$JIANGC" --check "$work/assert_link.jiang"
"$JIANGC" --dump-llvm -o "$work/assert_link.dump" "$work/assert_link.jiang"
if "$JIANGC" --emit-llvm -o "$work/assert_link.ll" "$work/assert_link.jiang" 2>"$work/assert_link.err"; then
    exit 1
fi
grep -qx conflicting_link_symbol "$work/assert_link.err"
grep -Fq 'assert_link.jiang:1:1' "$work/assert_link.err"
test ! -e "$work/assert_link.ll"

# 仅发射 main、invoke 和被取址的 twice。求值包装函数的未执行分支没有运行期依赖。
"$JIANGC" --emit-llvm -o "$work/reachable.ll" test/rebuild/run/comptime_reachable.jiang
test "$(grep -c '^define internal ' "$work/reachable.ll")" -eq 3

grep -Eq 'call i64 %v[0-9]+\(i64 1\)' "$work/reachable.ll"
if grep -Eq '@(malloc|free|dprintf)' "$work/reachable.ll"; then exit 1; fi
printf '%s\n' 'Int missing();' 'Int main() { missing() }' > "$work/missing.jiang"
"$JIANGC" --check "$work/missing.jiang"
for stage in sema core llvm; do
  "$JIANGC" "--dump-$stage" -o "$work/reachable.$stage" test/rebuild/run/comptime_reachable.jiang
  grep -F 'signature<@declaration,' "$work/reachable.$stage" | grep -Fq '#core.func.declaration'
  "$JIANGC" --function missing "--dump-$stage" -o "$work/missing.$stage" "$work/missing.jiang"
  grep -F 'signature<@missing,' "$work/missing.$stage" | grep -Fq '#core.func.declaration'
done
if "$JIANGC" --emit-llvm -o "$work/missing.ll" "$work/missing.jiang" 2>"$work/missing.err"; then exit 1; fi
grep -qx unsupported_syntax "$work/missing.err"
test ! -e "$work/missing.ll"

# 签名可以按需求出长度，不触发无关函数或不参与布局的常量。
cat > "$work/extent.jiang" <<'EOF'
Int[count] make() { [40, 2] }
const Int count = width();
Int width() { 2 }
const Int unused = 1 / 0;
Int broken() { missing }
EOF
"$JIANGC" --dump-signatures -o "$work/extent.sig" "$work/extent.jiang"
grep -Fq '@make, !core.aggregate.array<!core.arith.sindex<64>, 2>' "$work/extent.sig"
"$JIANGC" --function make --check "$work/extent.jiang"
sentinel=test/rebuild/run/extent_sentinel.jiang
"$JIANGC" --function make --dump-core -o "$work/extent.core" "$sentinel"
grep -Fq '!core.aggregate.array<!core.arith.ui<8>, 2, bits(255)>' "$work/extent.core"
grep -Fq 'core.aggregate.pack(%0, %1)' "$work/extent.core"
"$JIANGC" --emit-llvm -o "$work/extent.ll" "$sentinel"
grep -Fq 'internal global [3 x i8] [ i8 20, i8 22, i8 255 ]' "$work/extent.ll"
grep -Fq 'internal constant [1 x i8] [ i8 42 ]' "$work/extent.ll"
grep -Fq 'internal constant [3 x i1] [ i1 0, i1 1, i1 1 ]' "$work/extent.ll"
grep -Eq 'insertvalue .*i8 255, 2' "$work/extent.ll"
"$JIANGC" --emit-llvm -o "$work/extent-payload.ll" test/rebuild/run/extent_payload.jiang
grep -Fq '[i8 11, i8 20, i8 255, i8 11]' "$work/extent-payload.ll"
grep -Fq '[1 x i8] [i8 7]' "$work/extent-payload.ll"

# 借用绑定沿静态投影保留位置，转移独占权限时保留检查操作直到公共方言转换。
capture=test/rebuild/run/capture_nested.jiang
for stage in sema core llvm; do
  "$JIANGC" --function update "--dump-$stage" -o "$work/capture.$stage" "$capture"
done
grep -Fq 'jiang.place.field(' "$work/capture.sema"
test "$(grep -Fc 'jiang.ownership.borrow(' "$work/capture.sema")" -eq 2
grep -Fq 'core.mem.field(' "$work/capture.core"
grep -Fq 'llvm.field(' "$work/capture.llvm"
"$JIANGC" --emit-llvm -o "$work/capture.ll" "$capture"
grep -Fq 'getelementptr { { i64, i64 }, i64 }' "$work/capture.ll"
grep -Fq 'store i64 16, ptr' "$work/capture.ll"

# 第三批借用仍要检查。最后一个引用先使用时可写回，调换顺序必须拒绝。
{
  echo 'Int main() { Int x! = 0;'
  for ((i = 0; i < 129; i++)); do
    echo "Int&! r$i = x\$.mut_ref(); r$i\$.set(42);"
  done
} > "$work/loans.part"
cat "$work/loans.part" > "$work/live.jiang"
echo 'Int n = r128$.get(); x = 1; return n; }' >> "$work/live.jiang"
"$JIANGC" --check "$work/live.jiang"
cat "$work/loans.part" > "$work/conflict.jiang"
echo 'x = 1; return r128$.get(); }' >> "$work/conflict.jiang"
if "$JIANGC" --check "$work/conflict.jiang" 2>"$work/conflict.err"; then exit 1; fi
grep -qx mutable_borrow_conflict "$work/conflict.err"

# 动态行和固定列在各级 IR 中保留不同的投影，借用检查不引入运行时标签。
for stage in sema core llvm; do
  "$JIANGC" --function exercise "--dump-$stage" -o "$work/grid.$stage" test/rebuild/run/product_grid.jiang
done
grep -Fq 'jiang.place.index(' "$work/grid.sema"
grep -Fq 'jiang.place.field(' "$work/grid.sema"
grep -Fq 'core.mem.index(' "$work/grid.core"
grep -Fq 'core.mem.field(' "$work/grid.core"
grep -Fq 'llvm.index(' "$work/grid.llvm"
grep -Fq 'llvm.field(' "$work/grid.llvm"

# 引用在任意嵌套层级都按指针布局。混合宽度的载荷需要填充到三个字长。
sum_case=test/rebuild/run/sum_layout.jiang
for stage in sema core llvm; do
  "$JIANGC" --function exercise "--dump-$stage" -o "$work/sum.$stage" "$sum_case"
done
for op in inject discriminant payload; do
  grep -Fq "jiang.sema.$op(" "$work/sum.sema"
  grep -Fq "core.aggregate.$op(" "$work/sum.core"
  grep -Fq "llvm.$op(" "$work/sum.llvm"
done
"$JIANGC" --emit-llvm -o "$work/sum.ll" "$sum_case"
grep -Fq 'alloca { i32, [3 x i64] }' "$work/sum.ll"
"$JIANGC" --emit-llvm -o "$work/optional-ref.ll" test/rebuild/run/sum_optional.jiang
grep -Fq 'alloca { i1, [1 x i64] }' "$work/optional-ref.ll"

# 两次解引用只传入和返回一个地址。所指对象的独立来源只参与静态分析。
referent=test/rebuild/run/referent_nestedref.jiang
for stage in sema core llvm; do
  "$JIANGC" --function select "--dump-$stage" -o "$work/referent.$stage" "$referent"
done
test "$(grep -Fc 'jiang.ownership.deref(' "$work/referent.sema")" -eq 2
test "$(grep -Fc 'core.mem.field(' "$work/referent.core")" -eq 2
test "$(grep -Fc 'llvm.load(' "$work/referent.llvm")" -eq 2
"$JIANGC" --emit-llvm -o "$work/referent.ll" "$referent"
grep -Eq '^define internal ptr @[.]jiang[.]f[0-9]+\(ptr %v0\)' "$work/referent.ll"
"$JIANGC" --function exercise --dump-sema -o "$work/reborrow.sema" test/rebuild/run/referent_target.jiang
test "$(grep -Fc 'jiang.ownership.reborrow_slot(' "$work/reborrow.sema")" -eq 2

# 两个借用字段只降低为原记录中的两个值，生命周期检查无需运行时元数据。
region=test/rebuild/run/region_nested.jiang
for stage in sema core llvm; do
  "$JIANGC" --function make "--dump-$stage" -o "$work/region.$stage" "$region"
done
grep -Fq 'jiang.sema.pack(%0, %1)' "$work/region.sema"
grep -Fq 'core.aggregate.pack(%0, %1)' "$work/region.core"
grep -Fq 'llvm.pack(%0, %1)' "$work/region.llvm"

# 只请求调用者时按签名检查字段来源。仅交换返回契约的顺序就会使原调用者失效。
cat > "$work/region_call.jiang" <<'EOF'
@region(a, b)
struct Pair {
    @life(a)
    Int& left;
    @life(b)
    Int& right;
}
@life(return: (x, y))
Pair choose(Int& x, Int& y) { missing }
@life(return: x)
Int& caller(Int& x, Int& y) { choose(x, y).left }
EOF
"$JIANGC" --function caller --dump-sema -o "$work/region_call.sema" "$work/region_call.jiang"
grep -Fq 'jiang.sema.extract(' "$work/region_call.sema"
sed 's/return: (x, y)/return: (y, x)/' "$work/region_call.jiang" > "$work/region_swap.jiang"
if "$JIANGC" --function caller --dump-sema "$work/region_swap.jiang" 2>"$work/region_swap.err"; then exit 1; fi
grep -qx return_lifetime_source_not_allowed "$work/region_swap.err"

# 一次记录赋值写入 65 个位置。覆盖末项不能清除相邻字段的短借用。
{
  echo 'struct Many {'
  for ((i = 0; i < 65; i++)); do echo "Int& f$i!;"; done
  echo '} Int main() { Int x = 42; Many value!; { Int local = 2; value = Many('
  for ((i = 0; i < 65; i++)); do echo "f$i = local\$.ref(),"; done
  echo '); value.f64 = x$.ref(); }'
} > "$work/fields.part"
cat "$work/fields.part" > "$work/fields.jiang"
echo 'return value.f64$.get(); }' >> "$work/fields.jiang"
"$JIANGC" --check "$work/fields.jiang"
cat "$work/fields.part" > "$work/dead_field.jiang"
echo 'return value.f63$.get(); }' >> "$work/dead_field.jiang"
if "$JIANGC" --check "$work/dead_field.jiang" 2>"$work/dead_field.err"; then exit 1; fi
grep -qx borrowed_value_escape "$work/dead_field.err"

origin=test/rebuild/run/origin_exclusive.jiang
for stage in sema core llvm; do
  "$JIANGC" --function exercise "--dump-$stage" -o "$work/origin.$stage" "$origin"
done
grep -Fq 'jiang.ownership.reborrow_slot(' "$work/origin.sema"
grep -Eq 'exclusive<.* = core[.]mem[.]load[(]' "$work/origin.core"
grep -Eq 'exclusive<.* = llvm[.]load[(]' "$work/origin.llvm"
"$JIANGC" --function exercise --dump-sema -o "$work/origin.move" test/rebuild/run/origin_reinit.jiang
grep -Fq 'jiang.ownership.move(' "$work/origin.move"

# 第 129 次写入截断前两批的旧版本，同时保留最后写入的来源。
{
  echo 'Int main() { Int a! = 40; Int b! = 2; Int& slot! = a$.ref();'
  for ((i = 1; i < 128; i++)); do echo 'slot = a$.ref();'; done
  echo 'slot = b$.ref();'
} > "$work/slot.part"
cat "$work/slot.part" > "$work/slot.jiang"
echo 'Int&! w = a$.mut_ref(); return w$.get() + slot$.get(); }' >> "$work/slot.jiang"
"$JIANGC" --check "$work/slot.jiang"
cat "$work/slot.part" > "$work/slot_alias.jiang"
echo 'Int&! w = b$.mut_ref(); return w$.get() + slot$.get(); }' >> "$work/slot_alias.jiang"
if "$JIANGC" --check "$work/slot_alias.jiang" 2>"$work/slot_alias.err"; then exit 1; fi
grep -qx mutable_borrow_conflict "$work/slot_alias.err"

heap=test/rebuild/run/heap_transfer.jiang
for stage in sema core llvm; do
  "$JIANGC" "--dump-$stage" -o "$work/heap.$stage" "$heap"
done
for op in heap_alloc pointee heap_free; do
  grep -Fq "jiang.ownership.$op(" "$work/heap.sema"
  grep -Fq "core.mem.$op(" "$work/heap.core"
  grep -Fq "llvm.$op(" "$work/heap.llvm"
done
grep -Fq 'jiang.ownership.cleanup_pointee(' "$work/heap.sema"
grep -Fq 'jiang.ownership.drop(' "$work/heap.sema"
"$JIANGC" --emit-llvm -o "$work/heap.ll" "$heap"
grep -Fq 'call ptr @malloc(' "$work/heap.ll"
grep -Fq 'call void @free(' "$work/heap.ll"
grep -Fq 'call void @llvm.trap(' "$work/heap.ll"

drops=test/rebuild/run/drop_variants.jiang
for stage in sema core llvm; do
  "$JIANGC" --function exercise "--dump-$stage" -o "$work/drop.$stage" "$drops"
done
grep -Fq 'jiang.ownership.load_tag(' "$work/drop.sema"
grep -Fq 'jiang.ownership.drop(' "$work/drop.sema"
grep -Fq 'core.mem.load_tag(' "$work/drop.core"
grep -Eq 'core[.]func[.]call[(].*@Resource::@deinit' "$work/drop.core"
grep -Fq 'llvm.load_tag(' "$work/drop.llvm"
grep -Eq 'llvm[.]call[(].*@Resource::@deinit' "$work/drop.llvm"
"$JIANGC" --emit-llvm -o "$work/drop.ll" "$drops"
grep -Eq 'call void @[.]jiang[.]f[0-9]+[(]ptr ' "$work/drop.ll"

paths=test/rebuild/run/path_nested.jiang
for stage in sema core llvm; do
  "$JIANGC" --function exercise "--dump-$stage" -o "$work/path.$stage" "$paths"
done
# 嵌套字段的地址直接交给移动操作，不能提前读取完整的父记录。
awk '
  /jiang[.]place[.]field[(]/ { slot = $1; sub(/:$/, "", slot); next }
  slot && index($0, "jiang.ownership.move(" slot ")") { moved = 1 }
  { slot = "" }
  END { exit !moved }
' "$work/path.sema"
grep -Fq 'core.mem.field(' "$work/path.core"
grep -Fq 'core.mem.load(' "$work/path.core"
grep -Fq 'llvm.field(' "$work/path.llvm"
grep -Fq 'llvm.store(' "$work/path.llvm"
loan=test/rebuild/run/loan_move.jiang
for stage in sema core llvm; do
  "$JIANGC" --function transfer "--dump-$stage" -o "$work/loan.$stage" "$loan"
done
grep -Fq 'jiang.ownership.move_ref(' "$work/loan.sema"
grep -Fq 'jiang.ownership.deref(' "$work/loan.sema"
grep -Fq 'core.mem.alias(' "$work/loan.core"
grep -Fq 'llvm.alias(' "$work/loan.llvm"
"$JIANGC" --emit-llvm -o "$work/loan.ll" "$loan"
grep -Fq 'store i64 42, ptr' "$work/loan.ll"
grep -Fq 'load i64, ptr' "$work/loan.ll"

# 数组按元素类型与长度标识。按值数组通过临时位置进行动态投影，越界进入陷阱块。
view=test/rebuild/run/view_values.jiang
for stage in sema core llvm; do
  "$JIANGC" --function change "--dump-$stage" -o "$work/slice.$stage" "$view"
done
for op in borrow_slice subslice slice_index slice_length; do
  grep -Fq "jiang.ownership.$op(" "$work/slice.sema"
  grep -Fq "core.mem.$op(" "$work/slice.core"
  grep -Fq "llvm.$op(" "$work/slice.llvm"
done
"$JIANGC" --function main --dump-sema -o "$work/slice.alias" test/lang/lifetime/run/shared_slice_last_use.jiang
"$JIANGC" --function take --dump-sema -o "$work/slice.move" test/rebuild/run/view_transfer.jiang
grep -Fq 'jiang.ownership.move_slice(' "$work/slice.move"
grep -Fq 'jiang.ownership.reborrow_slice(' "$work/slice.alias"
"$JIANGC" --emit-llvm -o "$work/slice.ll" "$view"
grep -Fq 'extractvalue { ptr, i64 }' "$work/slice.ll"
grep -Fq 'getelementptr i64' "$work/slice.ll"
grep -Fq 'icmp ule i64' "$work/slice.ll"

array=test/rebuild/run/array_index.jiang
for stage in sema core llvm; do
  "$JIANGC" --function pick "--dump-$stage" -o "$work/array.$stage" "$array"
done
grep -Fq 'jiang.place.index(' "$work/array.sema"
grep -Fq 'core.aggregate.array<!core.arith.sindex<64>, 2>' "$work/array.core"
grep -Fq 'core.mem.index(' "$work/array.core"
grep -Fq 'llvm.index(' "$work/array.llvm"
grep -Fq 'llvm.trap(' "$work/array.llvm"
"$JIANGC" --emit-llvm -o "$work/array.ll" "$array"
grep -Fq 'icmp ult i64' "$work/array.ll"
grep -Fq 'getelementptr [2 x i64]' "$work/array.ll"

# 可选值在成功边提取载荷，备用表达式只编入空值路径。空记录仍保留独立存在位。
optional=test/rebuild/run/optional_coalesce.jiang
for stage in sema core llvm; do
  "$JIANGC" --function choose "--dump-$stage" -o "$work/optional.$stage" "$optional"
done
grep -Fq 'jiang.sema.discriminant(' "$work/optional.sema"
grep -Fq '!core.aggregate.sum<!core.arith.ui<1>, !core.aggregate.tuple,' "$work/optional.core"
test "$(grep -c 'core.func.signature<@read,' "$work/optional.core")" -eq 1
test "$(grep -c 'core.func.signature<@fallback,' "$work/optional.core")" -eq 1
test "$(grep -c 'core.aggregate.payload(' "$work/optional.core")" -eq 1
grep -Fq 'llvm.cond_br(' "$work/optional.llvm"
"$JIANGC" --emit-llvm -o "$work/optional.ll" test/rebuild/run/optional_storage.jiang
grep -Fq 'internal global { i1, [0 x i8] } { i1 1,' "$work/optional.ll"
grep -Fq 'internal global { i1, [1 x i64] } { i1 0,' "$work/optional.ll"

# 匿名元组按顺序保存元素类型，与记录复用构造、地址投影和 LLVM 按值传递。
tuple=test/rebuild/run/tuple_storage.jiang
for stage in sema core llvm; do
  "$JIANGC" --function make "--dump-$stage" -o "$work/tuple.$stage" "$tuple"
done
grep -Fq 'jiang.sema.pack(' "$work/tuple.sema"
grep -Fq 'core.aggregate.pack(' "$work/tuple.core"
grep -Fq '!core.aggregate.tuple<!core.arith.ui<8>, !core.aggregate.tuple<' "$work/tuple.core"
grep -Fq 'llvm.pack(' "$work/tuple.llvm"
"$JIANGC" --emit-llvm -o "$work/tuple.ll" "$tuple"
grep -Fq 'insertvalue { i8, { i64, i1 } }' "$work/tuple.ll"
grep -Fq 'getelementptr' "$work/tuple.ll"

# 嵌套借用先读取标签，只在成功边取地址。两个标签对应两层独立的物理存储。
# 布局属性贯穿方言转换，静态投影和普通引用均保留非对齐字段的实际地址。
layout=test/rebuild/run/packed_access.jiang
"$JIANGC" --dump-core -o "$work/layout.core" "$layout"
grep -Fq '#core.aggregate.layout<1, 16>' "$work/layout.core"
"$JIANGC" --emit-llvm -o "$work/layout.ll" "$layout"
grep -Fq '<{ i8, i64 }>, [0 x <16 x i8>]' "$work/layout.ll"
grep -Eq 'load i64, ptr %v[0-9]+, align 1' "$work/layout.ll"
# 紧凑载荷的非对齐重定位需要经过实际宿主链接驱动。
"$JIANGC" --linker "$LLVM_CLANG" -o "$work/packed-view" test/rebuild/check/packed_view.jiang
status=0
"$work/packed-view" || status=$?
test "$status" -eq 42

variant=test/rebuild/run/variant_nested.jiang
for stage in sema core llvm; do
  "$JIANGC" --function exercise "--dump-$stage" -o "$work/variant.$stage" "$variant"
  case "$stage" in
    sema) dialect=jiang.place ;;
    core) dialect=core.mem ;;
    llvm) dialect=llvm ;;
  esac
  test "$(grep -Fc "$dialect.load_tag(" "$work/variant.$stage")" -eq 2
  test "$(grep -Fc "$dialect.payload_address(" "$work/variant.$stage")" -eq 2
done
"$JIANGC" --emit-llvm -o "$work/variant.ll" "$variant"
grep -Eq ' = load i32, ptr %v[0-9]+$' "$work/variant.ll"
grep -Eq ' = getelementptr \{ i32, .+ \}, ptr %v[0-9]+, i32 0, i32 1$' "$work/variant.ll"
"$JIANGC" --function main --dump-sema -o "$work/noncopy.sema" test/rebuild/run/variant_noncopy.jiang
test "$(grep -Fc 'jiang.place.load_tag(' "$work/noncopy.sema")" -eq 2
if grep -Eq 'core.aggregate.sum.* = jiang.ownership.(copy|move)\(' "$work/noncopy.sema"; then exit 1; fi

# 先比较标签，三个非空成员各投影一次。全局存储只占最大载荷所需的两个字。
payload=test/rebuild/run/payload_storage.jiang
for stage in sema core llvm; do
  "$JIANGC" --function score "--dump-$stage" -o "$work/payload.$stage" "$payload"
  "$JIANGC" --function main "--dump-$stage" -o "$work/inject.$stage" "$payload"
done
test "$(grep -c 'jiang.sema.payload(' "$work/payload.sema")" -eq 3
test "$(grep -c 'core.aggregate.payload(' "$work/payload.core")" -eq 3
test "$(grep -c 'llvm.payload(' "$work/payload.llvm")" -eq 3
test "$(grep -c 'core.aggregate.discriminant(' "$work/payload.core")" -eq 1
grep -Fq 'jiang.sema.inject(' "$work/inject.sema"
grep -Fq 'core.aggregate.inject(' "$work/inject.core"
grep -Fq 'llvm.inject(' "$work/inject.llvm"
"$JIANGC" --emit-llvm -o "$work/payload.ll" "$payload"
grep -Fq 'internal global { i8, [2 x i64] } { i8 11, [2 x i64] [i64 40, i64 1] }' "$work/payload.ll"
grep -Fq 'getelementptr { i8, [2 x i64] }' "$work/payload.ll"

# 每个 switch 的匹配值和判别值只生成一次。同一分支的多个备选模式共用入口和调用。
choice=test/rebuild/run/switch_enum.jiang
for stage in sema core llvm; do
  "$JIANGC" --function choose "--dump-$stage" -o "$work/switch.$stage" "$choice"
done
test "$(grep -c 'jiang.sema.discriminant(' "$work/switch.sema")" -eq 1
test "$(grep -c 'core.aggregate.discriminant(' "$work/switch.core")" -eq 1
test "$(grep -c 'core.func.signature<@read,' "$work/switch.core")" -eq 1
test "$(grep -c 'core.func.signature<@visit,' "$work/switch.core")" -eq 3
grep -Fq 'core.cf.cond_br(' "$work/switch.core"
grep -Fq 'llvm.cond_br(' "$work/switch.llvm"
"$JIANGC" --emit-llvm -o "$work/switch.ll" "$choice"
grep -Fq ' = phi i64 ' "$work/switch.ll"
grep -Fq ' = icmp eq i8 ' "$work/switch.ll"
"$JIANGC" --dump-signatures -o "$work/switch.sig" test/rebuild/fail/switch_coverage.jiang
if "$JIANGC" -o "$work/bad-switch" test/rebuild/fail/switch_coverage.jiang 2>"$work/switch.err"; then exit 1; fi
grep -qx non_exhaustive_enum_switch "$work/switch.err"
test ! -e "$work/bad-switch"

# 枚举转换保留声明和底层整数类型。LLVM 文本使用原生整数布局，不生成额外包装。
enums=test/rebuild/run/enum_storage.jiang
for stage in sema core llvm; do
  "$JIANGC" "--dump-$stage" -o "$work/enum.$stage" "$enums"
done
for op in tag discriminant; do
  grep -Fq "jiang.sema.$op(" "$work/enum.sema"
  grep -Fq "core.aggregate.$op(" "$work/enum.core"
  grep -Fq "llvm.$op(" "$work/enum.llvm"
done
grep -Fq '!core.aggregate.tag<@Mode, !core.arith.si<32>>' "$work/enum.core"
grep -Fq '!core.aggregate.tag<@Offset, !core.arith.si<8>>' "$work/enum.core"
"$JIANGC" --emit-llvm -o "$work/enum.ll" "$enums"
grep -Fq 'internal global { i32, i8 } { i32 0, i8 255 }' "$work/enum.ll"
grep -Fq ' = phi i32 ' "$work/enum.ll"
grep -Fq ' = sext i8 ' "$work/enum.ll"

# 只查询签名或一个函数时，未使用的枚举成员可以有未求值的错误。
cat > "$work/enum-demand.jiang" <<'EOF'
enum Code { valid = Int(Code.last) + 1, invalid = Int(Code.invalid), next = 40, last, }
Int main() { Int(Code.valid) }
EOF
"$JIANGC" --dump-signatures -o "$work/enum.sig" "$work/enum-demand.jiang"
"$JIANGC" --function main --dump-core -o "$work/enum.main" "$work/enum-demand.jiang"
grep -Fq 'bits(42)' "$work/enum.main"
if "$JIANGC" --check "$work/enum-demand.jiang" 2>"$work/enum.err"; then exit 1; fi
grep -qx comptime_dependency_cycle "$work/enum.err"

# 记录类型保留声明身份，构造和字段读取经过每层验证，并在 LLVM 文本里按值传递。
records=test/rebuild/run/record_values.jiang
for stage in sema core llvm; do
  "$JIANGC" "--dump-$stage" -o "$work/record.$stage" "$records"
done
grep -Fq 'jiang.sema.pack(' "$work/record.sema"
grep -Fq 'jiang.sema.extract(' "$work/record.sema"
grep -Fq 'core.aggregate.pack(' "$work/record.core"
grep -Fq 'core.aggregate.extract(' "$work/record.core"
grep -Fq '!core.aggregate.record<@Result, !core.aggregate.record<@Pair,' "$work/record.core"
grep -Fq 'llvm.pack(' "$work/record.llvm"
grep -Fq 'llvm.extract(' "$work/record.llvm"
"$JIANGC" --emit-llvm -o "$work/record.ll" "$records"
grep -Fq ' = insertvalue { i64, i64 }' "$work/record.ll"
grep -Fq ' = extractvalue { i64, i64 }' "$work/record.ll"
grep -Fq ' = phi { { i64, i64 }, i1 }' "$work/record.ll"
"$JIANGC" --emit-llvm -o "$work/record-storage.ll" test/rebuild/run/record_storage.jiang
grep -Fq 'internal global { { i64, double }, i1, {  } }' "$work/record-storage.ll"

# 对有地址的记录只访问目标字段。复合赋值前后的读取与写入共享同一条位置链。
project=test/rebuild/run/field_order.jiang
for stage in sema core llvm; do
  "$JIANGC" --function main "--dump-$stage" -o "$work/field.$stage" "$project"
done
grep -Fq 'jiang.place.field(' "$work/field.sema"
grep -Fq 'core.mem.field(' "$work/field.core"
grep -Fq 'llvm.field(' "$work/field.llvm"
if grep -Fq 'core.aggregate.extract(' "$work/field.core"; then exit 1; fi
"$JIANGC" --emit-llvm -o "$work/field.ll" "$project"
grep -Fq 'getelementptr { i64, i64, i64 }, ptr @.jiang.g' "$work/field.ll"
"$JIANGC" --emit-llvm -o "$work/field-nested.ll" test/rebuild/run/field_alias.jiang
grep -Fq 'getelementptr { { i64, i64 } }, ptr %v' "$work/field-nested.ll"
grep -Fq 'getelementptr { i64, i64 }, ptr %v' "$work/field-nested.ll"

# 方法是记录符号下的函数。只请求一个方法时，其他方法体不参与检查。
cat > "$work/method-demand.jiang" <<'EOF'
struct Record {
    Int broken(self) { missing }
    Int caller(self) { self.broken() }
}
EOF
"$JIANGC" --dump-signatures -o "$work/method.sig" "$work/method-demand.jiang"
grep -Fq '@Record::@broken,' "$work/method.sig"
"$JIANGC" --function Record.caller --check "$work/method-demand.jiang"
if "$JIANGC" --function Record.broken --check "$work/method-demand.jiang" 2>"$work/broken.err"; then exit 1; fi
grep -qx unresolved_value "$work/broken.err"
module=test/rebuild/run/method_module.jiang
"$JIANGC" --function dep.Gauge.read --check "$module"
"$JIANGC" --function Meter.read --check "$module"
if "$JIANGC" --function dep.Gauge.hidden --check "$module" 2>"$work/hidden.err"; then exit 1; fi
grep -qx private_access "$work/hidden.err"
methods=test/rebuild/run/method_update.jiang
for stage in sema core llvm; do
  "$JIANGC" --function Box.update "--dump-$stage" -o "$work/method.$stage" "$methods"
done
grep -Fq 'jiang.ownership.deref(' "$work/method.sema"
grep -Fq 'jiang.ownership.exclusive<' "$work/method.sema"
grep -Fq 'jiang.ownership.shared<' "$work/method.sema"
test "$(grep -Fc 'jiang.ownership.borrow(' "$work/method.sema")" -eq 2
test "$(grep -Fc 'core.mem.alias(' "$work/method.core")" -eq 3
test "$(grep -Fc 'llvm.alias(' "$work/method.llvm")" -eq 3
"$JIANGC" --emit-llvm -o "$work/method.ll" "$methods"
grep -Eq '^define internal i64 @[.]jiang[.]f[0-9]+\(ptr %v0, i64 %v1\)' "$work/method.ll"
grep -Eq 'call void @[.]jiang[.]f[0-9]+\(ptr %v[0-9]+, i64 %v1\)' "$work/method.ll"

# 构造器的签名和调用共用目标位置，完成后再从该位置移出结果。
ctor=test/rebuild/run/constructor_flow.jiang
for stage in sema core llvm; do
  "$JIANGC" --function make "--dump-$stage" -o "$work/ctor.$stage" "$ctor"
done
grep -Fq 'jiang.place.uninit(' "$work/ctor.sema"
grep -Fq 'jiang.sema.init(' "$work/ctor.sema"
grep -Fq 'jiang.ownership.move(' "$work/ctor.sema"
grep -Fq 'core.func.call(' "$work/ctor.core"
grep -Fq 'core.mem.take(' "$work/ctor.core"
grep -Fq 'llvm.call(' "$work/ctor.llvm"
grep -Fq 'llvm.load(' "$work/ctor.llvm"
"$JIANGC" --emit-llvm -o "$work/ctor.ll" "$ctor"
grep -Eq '^define internal void @[.]jiang[.]f[0-9]+[(]ptr %v0, i64 %v1, i1 %v2[)]' "$work/ctor.ll"
"$JIANGC" --function Item.init --dump-sema -o "$work/ctor-body" "$ctor"
grep -Fq 'jiang.place.store(' "$work/ctor-body"
"$JIANGC" --function dep.Ticket.issue --check test/rebuild/run/constructor_module.jiang
cat > "$work/ctor-demand.jiang" <<'EOF'
struct Partial { Int x; init(self) { return; } }
Partial make() { Partial() }
EOF
"$JIANGC" --function make --check "$work/ctor-demand.jiang"
if "$JIANGC" --function Partial.init --check "$work/ctor-demand.jiang" 2>"$work/ctor.err"; then exit 1; fi
grep -qx missing_field_initializer "$work/ctor.err"

# 只检查调用方时，按需推导带借用字段的构造器，并保留调用方自身的转换边界。
borrowed=test/rebuild/run/initlife_forward.jiang
"$JIANGC" --function forward --dump-sema -o "$work/initlife.sema" "$borrowed"
test "$(grep -c '^jiang.sema.func(' "$work/initlife.sema")" -eq 1
grep -Fq 'jiang.sema.init(' "$work/initlife.sema"
if "$JIANGC" --function main --check test/rebuild/fail/initlife_escape.jiang 2>"$work/escape.err"; then exit 1; fi
grep -qx borrowed_value_escape "$work/escape.err"
"$JIANGC" --function swap_pair --check test/lang/lifetime/check/init_lifetime_paths.jiang
if "$JIANGC" --function swap_pair --check test/lang/lifetime/fail/init_lifetime_target_path_mismatch.jiang \
    2>"$work/swap.err"; then exit 1; fi
grep -qx return_lifetime_source_not_allowed "$work/swap.err"

# 检查调用方按需取得的写回来源。签名检查不要求声明提供函数体。
writeback=test/rebuild/run/writeback_forward.jiang
"$JIANGC" --function update --dump-sema -o "$work/writeback.sema" "$writeback"
test "$(grep -c '^jiang.sema.func(' "$work/writeback.sema")" -eq 1
test "$(grep -c 'jiang.sema.call(' "$work/writeback.sema")" -eq 2
"$JIANGC" --emit-llvm -o "$work/writeback.ll" "$writeback"
grep -Eq '^define internal ptr @[.]jiang[.]f[0-9]+[(]ptr %v0, ptr %v1[)]' "$work/writeback.ll"
# 只查询调用方不检查被调方的局部逃逸。完整检查仍须拒绝该实现。
"$JIANGC" --function main --check test/rebuild/fail/writeback_bad.jiang
if "$JIANGC" --check test/rebuild/fail/writeback_bad.jiang 2>"$work/writeback.err"; then exit 1; fi
grep -qx borrowed_value_escape "$work/writeback.err"
if "$JIANGC" --function reset --check test/rebuild/fail/bound_field_missing_slice.jiang 2>"$work/missing.err"; then
  exit 1
fi
grep -qx implicit_lifetime_contract_requires_attribute "$work/missing.err"
for sample in direct extern_y; do
  if "$JIANGC" --function exercise --check "test/rebuild/fail/bound_field_$sample.jiang" 2>"$work/field.err"; then
    exit 1
  fi
  grep -qx mutable_borrow_conflict "$work/field.err"
done
"$JIANGC" --function projected_return_targets --check test/lang/lifetime/check/projected_return_life_target.jiang

rebound=test/rebuild/run/rebound_forward.jiang
"$JIANGC" --function select --dump-sema -o "$work/rebound.sema" "$rebound"
test "$(grep -c '^jiang.sema.func(' "$work/rebound.sema")" -eq 1
grep -q 'jiang.ownership.reborrow_slot(' "$work/rebound.sema"
grep -q 'jiang.place.store(' "$work/rebound.sema"
"$JIANGC" --emit-llvm -o "$work/rebound.ll" "$rebound"
for sample in back_bad mixed_read weak; do
  if "$JIANGC" --function choose --check "test/rebuild/fail/rebound_$sample.jiang" 2>"$work/rebound.err"; then
    exit 1
  fi
  grep -qx borrowed_value_escape "$work/rebound.err"
done

# 静态地址经原有位置和借用操作逐层下降。引用初值不能引用 SSA 临时量或依赖启动代码。
static_ref=test/rebuild/run/static_ref_nested.jiang
for stage in sema core llvm; do
  "$JIANGC" "--dump-$stage" -o "$work/static-ref.$stage" "$static_ref"
done
grep -Fq 'jiang.place.global() #core.mem.binding<@target,' "$work/static-ref.sema"
grep -Fq 'jiang.ownership.borrow(' "$work/static-ref.sema"
grep -Fq 'core.mem.address_of() #core.mem.binding<@rows,' "$work/static-ref.core"
grep -Fq 'llvm.global() #core.mem.binding<@target,' "$work/static-ref.llvm"
"$JIANGC" --emit-llvm -o "$work/static-ref.ll" "$static_ref"
grep -Eq '^@[.]jiang[.]g[0-9]+ = internal constant ptr getelementptr .*ptr getelementptr .*ptr @[.]jiang[.]g[0-9]+,' "$work/static-ref.ll"
if grep -Eq 'global_ctors|^@[.]jiang[.]g[0-9]+ = .*%v' "$work/static-ref.ll"; then exit 1; fi
"$JIANGC" --emit-llvm -o "$work/const-value.ll" test/rebuild/run/static_ref_no_storage.jiang
if grep -Eq '^@[.]jiang[.]g[0-9]+' "$work/const-value.ll"; then exit 1; fi
"$JIANGC" --emit-llvm -o "$work/const-module.ll" test/rebuild/run/static_ref_module.jiang
test "$(grep -Ec '^@[.]jiang[.]g[0-9]+ = internal constant i(32|64) 32$' "$work/const-module.ll")" -eq 1
"$JIANGC" --function view --dump-sema -o "$work/const-view.sema" test/rebuild/run/static_ref_late.jiang
grep -Fq 'jiang.place.address_of() #core.mem.binding<@answer,' "$work/const-view.sema"
test "$(grep -c '^jiang.sema.func(' "$work/const-view.sema")" -eq 1
if "$JIANGC" --emit-llvm -o "$work/no-ref.ll" test/rebuild/fail/static_ref_runtime_read.jiang \
  2>"$work/static-ref.err"; then exit 1; fi
grep -qx comptime_global_not_supported "$work/static-ref.err"
test ! -e "$work/no-ref.ll"

# 切片元素的来源通过子区间和索引传播。全局视图按原数组的元素大小计算常量偏移。
"$JIANGC" --function first --dump-sema -o "$work/sub.sema" test/rebuild/run/slice_leaf_sub.jiang
grep -Fq 'jiang.ownership.subslice(' "$work/sub.sema"
grep -Fq 'jiang.ownership.slice_index(' "$work/sub.sema"
if "$JIANGC" --function first --check test/rebuild/fail/slice_leaf_wrong_sub.jiang \
  2>"$work/sub.err"; then exit 1; fi
grep -qx return_lifetime_source_not_allowed "$work/sub.err"
# 枚举的两个地址分别在静态初值中重定位，保留中间的长度和末尾字段。
"$JIANGC" --emit-llvm -o "$work/sum-slices.ll" test/rebuild/run/slice_sum.jiang
grep -E '^@[.]jiang[.]g.*internal constant .*i8 253,' "$work/sum-slices.ll" > "$work/sum-slices.init"
test "$(grep -o 'ptrtoint (ptr getelementptr' "$work/sum-slices.init" | wc -l)" -eq 2
grep -Fq 'to i64), i64 1, i64 ptrtoint' "$work/sum-slices.init"
grep -Fq 'to i64), i64 2, i64 9' "$work/sum-slices.init"
if grep -Eq 'global_ctors|^@[.]jiang[.]g[0-9]+ = .*%v' "$work/sum-slices.ll"; then exit 1; fi

"$JIANGC" --emit-llvm -o "$work/views.ll" test/rebuild/run/slice_leaf_nested.jiang
grep -Eq '^@[.]jiang[.]g.*internal constant .*getelementptr \(i64, ptr @[.]jiang[.]g[0-9]+, i64 2\), i64 2' "$work/views.ll"
grep -Eq '^@[.]jiang[.]g.*getelementptr \(\{ \{ ptr, i64 \} \}, ptr @[.]jiang[.]g[0-9]+, i64 1\), i64 1' "$work/views.ll"
if grep -Eq 'global_ctors|^@[.]jiang[.]g[0-9]+ = .*%v' "$work/views.ll"; then exit 1; fi

# 按值移动、字段传参和写回的子借用在所有权方言中保持可区分。
"$JIANGC" --function change --dump-sema -o "$work/view-call.sema" test/rebuild/run/view_field_via.jiang
test "$(grep -Fc 'jiang.ownership.reborrow_slot(' "$work/view-call.sema")" -eq 2
if grep -Fq 'jiang.ownership.move' "$work/view-call.sema"; then exit 1; fi
"$JIANGC" --function exercise --dump-sema -o "$work/view-move.sema" test/rebuild/run/view_field_source.jiang
grep -Fq 'jiang.ownership.move_slice(' "$work/view-move.sema"
"$JIANGC" --function exercise --dump-sema -o "$work/view-reset.sema" test/rebuild/run/view_field_release.jiang
grep -Fq 'jiang.ownership.reborrow_slice(' "$work/view-reset.sema"
if "$JIANGC" --function exercise --check test/rebuild/fail/view_field_parent.jiang \
  2>"$work/view-reset.err"; then exit 1; fi
grep -qx mutable_borrow_conflict "$work/view-reset.err"

# 所有者替换和作用域结束各析构一次。检查所选函数时也须验证依赖的借用写回。
for stage in sema core llvm; do
  "$JIANGC" --function exercise "--dump-$stage" -o "$work/owner.$stage" test/rebuild/run/owner_loan_drop.jiang
done
grep -Fq 'jiang.ownership.pointee(' "$work/owner.sema"
test "$(grep -Fc 'jiang.ownership.drop(' "$work/owner.sema")" -eq 2
test "$(grep -Fc 'core.func.call(' "$work/owner.core")" -eq 2
test "$(grep -Fc 'llvm.heap_free(' "$work/owner.llvm")" -eq 2
if "$JIANGC" --function overwrite --check test/lang/ownership/fail/owner_borrow_external_store.jiang \
  2>"$work/owner-store.err"; then exit 1; fi
grep -qx borrowed_value_escape "$work/owner-store.err"
if "$JIANGC" --function escape --check test/lang/ownership/fail/owner_default_init_borrow_escape.jiang \
  2>"$work/owner-return.err"; then exit 1; fi
grep -qx borrowed_value_escape "$work/owner-return.err"

# 字符保留独立类型。字符串的三个使用位置共享同一个带哨兵的静态数组。
"$JIANGC" --dump-signatures --function choose -o "$work/char.sig" test/rebuild/run/literal_choose.jiang
grep -Fq '!core.aggregate.tag<@builtin.Char, !core.arith.ui<32>>' "$work/char.sig"
for stage in sema core llvm; do
  "$JIANGC" "--dump-$stage" -o "$work/string.$stage" test/rebuild/run/literal_pool.jiang
done
grep -Fq 'jiang.ownership.borrow_slice(' "$work/string.sema"
grep -Fq 'core.mem.pointer_index(' "$work/string.core"
grep -Fq 'llvm.pointer_index(' "$work/string.llvm"
"$JIANGC" --emit-llvm -o "$work/string.ll" test/rebuild/run/literal_pool.jiang
test "$(grep -Ec '^@[.]jiang[.]g[0-9]+ = internal constant' "$work/string.ll")" -eq 1
grep -Fq '[6 x i8] [ i8 42, i8 0, i8 230, i8 177, i8 159, i8 0 ]' "$work/string.ll"
if grep -Eq '@malloc|@free|global_ctors' "$work/string.ll"; then exit 1; fi
if "$JIANGC" --function main --check test/rebuild/fail/literal_ret.jiang 2>"$work/char.err"; then exit 1; fi
grep -qx return_type_mismatch "$work/char.err"

# 动态元素分配与拥有者分开验证。移动到公共方言后仍有独立语义，发射时才按读取处理。
for stage in core llvm; do
  "$JIANGC" "--dump-$stage" -o "$work/buffer.$stage" test/rebuild/run/buffer_across.jiang
  "$JIANGC" "--dump-$stage" -o "$work/take.$stage" test/rebuild/run/buffer_fresh.jiang
done
for op in buffer_alloc buffer_free pointer_null pointer_equal pointer_range; do
  grep -Fq "core.mem.$op(" "$work/buffer.core"
  grep -Fq "llvm.$op(" "$work/buffer.llvm"
done
grep -Fq 'core.mem.take(' "$work/take.core"
grep -Fq 'llvm.load(' "$work/take.llvm"
if grep -Fq 'llvm.take(' "$work/take.llvm"; then exit 1; fi
"$JIANGC" --emit-llvm -o "$work/buffer.ll" test/rebuild/run/buffer_across.jiang
grep -Fq 'call ptr @.jiang.buffer_alloc(' "$work/buffer.ll"
grep -Fq 'call { i64, i1 } @llvm.umul.with.overflow.i64(' "$work/buffer.ll"
grep -Fq 'call void @free(' "$work/buffer.ll"

# 显式切片转换保留原地址和长度。常量物化时，中间区间的末端可以落在数组内部。
cast_slice=test/rebuild/run/slice_cast_middle.jiang
for stage in sema core llvm; do
  "$JIANGC" --function marked "--dump-$stage" -o "$work/cast.$stage" "$cast_slice"
done
grep -Fq 'jiang.ownership.cast_slice(' "$work/cast.sema"
grep -Fq 'core.mem.cast_slice(' "$work/cast.core"
grep -Fq 'llvm.cast_slice(' "$work/cast.llvm"
"$JIANGC" --emit-llvm -o "$work/cast.ll" "$cast_slice"
if grep -Fq 'ret { ptr, i64 } %v0' "$work/cast.ll"; then exit 1; fi
# 同一函数也从运行期调用时，仍应生成零开销的转换。
sed '/^Int main() {/a\
    assert(marked(data[1..3]).length == 2);
' "$cast_slice" > "$work/cast-runtime.jiang"
"$JIANGC" --emit-llvm -o "$work/cast-runtime.ll" "$work/cast-runtime.jiang"
grep -Fq 'ret { ptr, i64 } %v0' "$work/cast-runtime.ll"
grep -Eq 'getelementptr \(i64, ptr @.jiang.g[0-9]+, i64 1\), i64 2' "$work/cast.ll"

# 拥有者的清理在源方言按存活标记执行。后缀保留哨兵，任意区间不能伪造该保证。
for stage in sema core llvm; do
  "$JIANGC" --function exercise "--dump-$stage" -o "$work/owned.$stage" test/rebuild/run/owned_slice_nested.jiang
  "$JIANGC" --function exercise "--dump-$stage" -o "$work/tail.$stage" test/rebuild/run/owned_slice_tail.jiang
  grep -Fq '!core.mem.owned_slice<' "$work/owned.$stage"
done
grep -Fq 'jiang.ownership.cleanup_slice(' "$work/owned.sema"
grep -Fq 'jiang.ownership.suffix(' "$work/tail.sema"
for op in heap_alloc borrow_slice slice_index heap_free; do
  grep -Fq "core.mem.$op(" "$work/owned.core"
  grep -Fq "llvm.$op(" "$work/owned.llvm"
done
grep -Fq 'core.mem.suffix(' "$work/tail.core"
grep -Fq 'llvm.suffix(' "$work/tail.llvm"
"$JIANGC" --emit-llvm -o "$work/owned.ll" test/rebuild/run/owned_slice_terminated.jiang
grep -Fq 'call ptr @.jiang.heap_alloc(i64 5)' "$work/owned.ll"
grep -Fq 'load { ptr, i64 }' "$work/owned.ll"
grep -Fq 'call void @free(' "$work/owned.ll"

static=test/rebuild/run/static_init.jiang
for stage in sema core llvm; do
  "$JIANGC" "--dump-$stage" -o "$work/static.$stage" "$static"
done
grep -Fq 'jiang.place.global() #core.mem.binding<@counter,' "$work/static.sema"
grep -Fq 'core.mem.address_of() #core.mem.binding<@counter,' "$work/static.core"
grep -Fq 'llvm.global() #core.mem.binding<@counter,' "$work/static.llvm"
"$JIANGC" --emit-llvm -o "$work/static.ll" "$static"
grep -Eq '^@[.]jiang[.]g[0-9]+ = internal global i(32|64) 21$' "$work/static.ll"
grep -Eq '^@[.]jiang[.]g[0-9]+ = internal constant i(32|64) 20$' "$work/static.ll"
grep -Eq '^@[.]jiang[.]g[0-9]+ = internal global i(32|64) 0$' "$work/static.ll"
if grep -Eq 'global_ctors|call .*@[.]jiang[.]f0\(' "$work/static.ll"; then exit 1; fi
if "$JIANGC" -o "$work/no-global" test/rebuild/fail/static_write.jiang 2>"$work/global.err"; then exit 1; fi
grep -qx comptime_global_not_supported "$work/global.err"
test ! -e "$work/no-global"

deferred=test/rebuild/run/deferred.jiang
"$JIANGC" --function choose --dump-sema -o "$work/deferred.sema" "$deferred"
# 定向转储保留跨模块绑定与解析图，只筛选正文。局部和导入的 Token 同名。
bound=test/rebuild/run/bound_paths.jiang
jir="$work/bound.jir"
"$JIANGC" --function read --dump-sema-all -o "$jir" "$bound"
grep -Eq 'nominal_header.*binding<@[^,]+::@<types>::@Token,' "$jir"
grep -Fq 'nominal_header() #jiang.sema.binding<@<types>::@Token,' "$jir"
grep -Fq 'parameter() #jiang.sema.binding<@read::@T,' "$jir"
grep -Eq 'declared.*#core.func.signature<@read,' "$jir"
grep -E '^jiang\.sema\.' "$jir" | cut -d '(' -f 1 > "$work/bound.roots"
printf '%s\n' jiang.sema.bindings jiang.sema.resolution jiang.sema.func | cmp - "$work/bound.roots"
"$JIANGC" --function read --dump-sema -o "$work/read.body" "$bound"
sed -n '/^jiang\.sema\.func(/,$p' "$jir" | cmp - "$work/read.body"
if "$JIANGC" --function absent --dump-sema-all "$bound" > "$work/absent.jir" 2>"$work/absent.err"; then exit 1; fi
grep -qx unknown_function "$work/absent.err"
test ! -s "$work/absent.jir"
# 模块路径和显式别名经同一条重载链选择公开项。只交付 main，声明图仍保留私有族首。
overloads="$work/overload-module.jir"
"$JIANGC" --function main --dump-sema-all -o "$overloads" test/rebuild/run/overload_module.jiang
grep -Eq 'binding<@read, 0, -1, @[^,]+::@read,' "$overloads"
grep -Eq 'function_header.*binding<@[^,]+::@read, .*<overload[.]read[.]1>' "$overloads"
if grep -Eq 'declared.*signature<@[^,]+::@read,' "$overloads"; then exit 1; fi
test "$(grep -c '^jiang.sema.func(' "$overloads")" -eq 1
test "$(grep -Ec 'jiang[.]sema[.]call.*signature<@[^,]+::@<overload[.]read[.]1>,' "$overloads")" -eq 2
# 泛型实参可以依赖外层形参，已检查的调用必须有目标签名。歧义时不交付部分 JIR。
typed="$work/typed-call.jir"
"$JIANGC" --dump-sema-all -o "$typed" test/rebuild/run/typed_call_boundary.jiang
grep -Eq 'generic_call<@forward, .*declaration<@foo, .*arguments<!core.generic.type<@forward::@T>' "$typed"
grep -Eq 'jiang\.sema\.call\(.*\) #core\.func\.signature<@foo::@<instance\.[0-9]+>, !core\.generic\.type<@forward::@T>' "$typed"
grep -Fq 'core.arith.addi(' "$typed"
if grep -Eq '(!jiang\.sema\.pending|#jiang\.sema\.unresolved)' "$typed"; then exit 1; fi
if "$JIANGC" --dump-sema-all test/rebuild/fail/overload_ambiguous.jiang > "$work/ambiguous.jir" 2>"$work/ambiguous.err"; then exit 1; fi
grep -qx ambiguous_call_overload "$work/ambiguous.err"
test ! -s "$work/ambiguous.jir"
# 定向检查可以跳过无关正文。完整交付不能把未解析引用留在另一份 Body 中。
unresolved=test/rebuild/fail/direct_ir_unresolved.jiang
"$JIANGC" --function main --dump-sema-all "$unresolved" > "$work/main-only.jir"
grep -Fq 'jiang.sema.func(' "$work/main-only.jir"
if "$JIANGC" --dump-sema-all "$unresolved" > "$work/unresolved.jir" 2>"$work/unresolved.err"; then exit 1; fi
grep -qx unresolved_value "$work/unresolved.err"
test ! -s "$work/unresolved.jir"
# 独立解析图入口在转换前重建索引。比较带完整符号的事实并保留重数，忽略并行提交顺序。
for case_name in bound_paths overload_module typed_call_boundary; do
  input="test/rebuild/run/$case_name.jiang"
  "$JIANGC" --dump-resolution -o "$work/$case_name.rebuilt" "$input"
  "$JIANGC" --dump-sema-all -o "$work/$case_name.all" "$input"
  sed -n '/^jiang[.]sema[.]resolution()/,/^}/p' "$work/$case_name.all" > "$work/$case_name.graph"
  for variant in rebuilt graph; do
    grep -E '^[ ]+jiang[.]sema[.](declared|entry|obligation|implements)\(' "$work/$case_name.$variant" |
      LC_ALL=C sort > "$work/$case_name.$variant.facts"
  done
  cmp "$work/$case_name.rebuilt.facts" "$work/$case_name.graph.facts"
done
# 同一会话内比较源码与嵌套 DSL。只归一化根符号，调用目标、实例身份和操作数必须一致。
roles=test/rebuild/run/language_equivalence
"$JIANGC" --dump-sema -o "$work/roles.sema" "$roles"
sed -n '/^jiang\.sema\.func() #core\.func\.signature<@native,/,/^}/p' "$work/roles.sema" > "$work/native.sema"
sed -n '/^jiang\.sema\.func() #core\.func\.signature<@expanded,/,/^}/p' "$work/roles.sema" |
    sed '1s/<@expanded,/<@native,/' > "$work/expanded.sema"
grep -Fq 'jiang.sema.call(%0) #core.func.signature<@identity::' "$work/native.sema"
grep -Fq 'jiang.sema.call(%1) #core.func.signature<@select,' "$work/native.sema"
cmp "$work/native.sema" "$work/expanded.sema"
for failure in borrow private; do
    dsl_path="test/rebuild/fail/language_$failure"
    if "$JIANGC" --check "$dsl_path" > "$work/$failure.out" 2>"$work/$failure.err"; then exit 1; fi
    case "$failure" in
        borrow) site=4:37; code=borrowed_value_escape ;;
        private) site=4:22; code=private_access ;;
    esac
    grep -Fqx "$dsl_path/main.jiang:$site" "$work/$failure.err"
    grep -Fqx "$code" "$work/$failure.err"
done
providers="$work/implementations.ir"
"$JIANGC" --dump-resolution -o "$providers" test/rebuild/run/conformance_priority.jiang
for form in concrete pattern instance; do
    grep -F "jiang.sema.implements() #jiang.sema.$form<" "$providers" | grep -Fq '#jiang.sema.traits<@Value>'
done
if grep -Fq 'jiang.sema.declaration(' "$providers"; then exit 1; fi
decls="$work/declarations.ir"
"$JIANGC" --dump-resolution -o "$decls" test/rebuild/run/extent_dependency.jiang
grep -Eq 'declared.*record_layout<0, @Wrapper>.*layout<.*array<.* 2>' "$decls"
grep -Eq 'declared.*record_layout<1, @Header>.*layout<.*array<.* 2>' "$decls"
grep -Eq 'declared.*signature.*#core.func.signature<@compute,' "$decls"
if grep -Fq 'jiang.sema.declaration(' "$decls"; then exit 1; fi
# 泛型记录布局和方法签名独立完成。同一声明索引由不同的接收者实例共享。
cat >"$work/members.jiang" <<'EOF'
struct Left<T: Copyable> {
    T value;
    Right<T> right(self) { Right<T>(value = self.value) }
}
struct Right<T: Copyable> {
    T value;
    Left<T> left(self) { Left<T>(value = self.value) }
}
Int main() {
    Left<Int> a = Left<Int>(value = 42);
    a.right().left().value
}
EOF
"$JIANGC" --dump-resolution -o "$work/recursive-members.ir" "$work/members.jiang"
for owner in Left Right; do
  index=0
  if [[ "$owner" == Right ]]; then index=1; fi
  method="declared.*member_signature<$index, @$owner"
  test "$(grep -c "$method>" "$work/recursive-members.ir")" -eq 1
  grep -Eq "$method::@instance.*#core.func.signature" "$work/recursive-members.ir"
done
if grep -Fq 'jiang.sema.declaration(' "$work/recursive-members.ir"; then exit 1; fi
# 跨模块只读字段不绑定实例方法。两次调用同一重载组只需两个签名。
cat >"$work/box.jiang" <<'EOF'
public struct Box<T: Copyable> {
    public T value;
    public Int used(self) { 21 }
    public Int unused(self) { 7 }
    public Int used(self, Int x) { x }
}
EOF
cat >"$work/lookup.jiang" <<'EOF'
alias dep = import "./box.jiang";
Int field() { dep.Box<Int> x = dep.Box(value = 42); x.value }
Int method() { dep.Box<Int> x = dep.Box(value = 42); x.used() + x.used(21) }
Int main() { assert(field() == 42); method() }
EOF
"$JIANGC" --function field --dump-resolution -o "$work/field.ir" "$work/lookup.jiang"
grep -Eq 'record_layout<.*@Box::@instance' "$work/field.ir"
if grep -Eq 'member_signature<.*@Box::@instance' "$work/field.ir"; then exit 1; fi
"$JIANGC" --function method --dump-resolution -o "$work/method.ir" "$work/lookup.jiang"
test "$(grep -c 'member_signature<.*@Box::@instance' "$work/method.ir")" -eq 2
for slot in 0 2; do
  grep -Eq "declared.*member_signature<$slot, .*@Box::@instance.*::@used" "$work/method.ir"
done
aliases=test/rebuild/run/module_conditional.jiang
"$JIANGC" --dump-resolution -o "$work/aliases.ir" "$aliases"
grep -Eq 'alias_bound.*#jiang.sema.next, #jiang.sema.selected, #jiang.sema.value>.*::@value>' "$work/aliases.ir"
test "$(grep -c 'module_selection.*selected_module' "$work/aliases.ir")" -eq 3
if grep -Fq 'jiang.sema.declaration(' "$work/aliases.ir"; then exit 1; fi
if grep -Fq 'jiang.sema.alias_path(' "$work/aliases.ir"; then exit 1; fi
calls="$work/calls.ir"
"$JIANGC" --dump-resolution -o "$calls" test/rebuild/run/generic_function_context.jiang
grep -Fq 'jiang.sema.inferred_call() #core.generic.declaration<@id, @id::@T>' "$calls"
grep -Fq '#core.generic.instance<#core.generic.declaration<@id, @id::@T>, #core.generic.arguments<!core.arith.ui<8>>>' \
    "$calls"
grep -Eq 'inferred_call.*@id,.*expected<.*ui<8>>.*defaults<1, .*sindex.*arguments<.*ui<8>>' "$calls"
grep -Eq 'inferred_call.*@count,.*typed<2, .*ui<8>>.*defaults<1, .*sindex.*arguments<.*ui<8>>' "$calls"
"$JIANGC" --dump-resolution -o "$calls" test/rebuild/run/generic_function_named.jiang
grep -Eq 'inferred_call.*@measure,.*typed<2, .*ui<8>, 1, .*sindex.*arguments<.*sindex.*ui<8>>' "$calls"
"$JIANGC" --dump-resolution -o "$calls" test/rebuild/run/generic_method_context.jiang
grep -Eq 'inferred_call.*@Ops::@empty,.*expected<.*sindex.*arguments<.*sindex' "$calls"
grep -Eq 'inferred_call.*@Ops::@pick,.*defaults<3, .*sindex.*arguments<.*ui<8>>' "$calls"
"$JIANGC" --dump-resolution -o "$calls" test/rebuild/run/overload_numeric.jiang
grep -Eq 'selected_call.*candidate<@read, 2, 0, 2>.*candidate<@read.1, 2, 0, 2>.*candidate<@read.2, 2, 0, 4>$' "$calls"
"$JIANGC" --dump-resolution -o "$calls" test/rebuild/run/overload_context.jiang
grep -Fq 'selected_call() #jiang.sema.overloads<#jiang.sema.candidate<@add, 2, 0, 2, 2>>' "$calls"
if grep -Fq 'jiang.sema.overload(' "$calls"; then exit 1; fi
"$JIANGC" --dump-resolution -o "$calls" test/rebuild/run/fn_effect_overload.jiang
grep -Eq 'function_ref.*probe<.*unsafe.*signatures<.*@plain,' "$calls"
grep -Eq 'selected_ref.*take_address<.*unsafe.*signatures<.*@value,.*unsafe' "$calls"
"$JIANGC" --dump-resolution -o "$calls" test/rebuild/run/named_callback_apply.jiang
grep -Eq 'selected_ref.*take_address<.*contract<.*life<.*signatures<.*@pick,.*contract<.*life<' "$calls"
"$JIANGC" --dump-resolution -o "$calls" test/lang/function/run/function_pointer_overload.jiang
test "$(grep -c 'selected_ref.*take_address<.*signatures<.*@Meter::@value,' "$calls")" -eq 4
nominal="$work/nominal.ir"
"$JIANGC" --dump-resolution -o "$nominal" test/rebuild/run/where_shape_extension.jiang
grep -Fq '#core.generic.instance<#core.generic.declaration<@Wrap, @Wrap::@S>, #core.generic.arguments<' "$nominal"
grep -Eq 'nominal_instance.*nominal<@Pair::@instance.*arguments<.*const_arg<.*bits\(42\)' "$nominal"
grep -Eq 'nominal_instance.*nominal<@Wrap::@instance.*arguments<.*record<@Pair::@instance' "$nominal"
"$JIANGC" --dump-resolution -o "$nominal" test/rebuild/run/generic_sum_nested.jiang
for width in 16 32; do
    grep -Eq "nominal_instance.*nominal<@Choice::@instance.*arguments<!core.arith.ui<$width>" "$nominal"
done
grep -Fq '#jiang.sema.layout<!core.aggregate.sum<!core.aggregate.tag<@Choice::@instance' "$nominal"
"$JIANGC" --dump-resolution -o "$nominal" test/rebuild/run/generic_sum_tag.jiang
grep -Fq '#jiang.sema.layout<!core.aggregate.tag<@Level::@instance' "$nominal"
"$JIANGC" --dump-resolution -o "$nominal" test/rebuild/run/overload_nominal.jiang
grep -Eq 'nominal_instance.*layout<.*record<@Box::@instance.*record<@Wrap::@instance' "$nominal"
"$JIANGC" --dump-resolution -o "$nominal" test/rebuild/run/trait_assoc_nested.jiang
test "$(grep -c 'nominal_instance.*nominal<@Wrap::' "$nominal")" -eq 2
grep -Eq 'nominal_instance.*nominal<@Choice::.*arguments<.*record<@Wrap::.*sindex' "$nominal"
members=test/rebuild/run/extension_priority.jiang
"$JIANGC" --function main --dump-resolution -o "$work/members.ir" "$members"
grep -Eq 'receiver.*#jiang.sema.methods<0, #jiang.sema.selected<@extend.0::@instance' "$work/members.ir"
"$JIANGC" --dump-resolution -o "$work/qualified.ir" test/rebuild/run/extension_namespace.jiang
for name in Float Float32 Float64 Double; do
    grep -Fq "#jiang.sema.methods<#jiang.sema.$name," "$work/qualified.ir"
done
"$JIANGC" --dump-resolution -o "$work/supplied.ir" test/rebuild/run/conformance_shadow.jiang
# 可复用的实例直接绑定约束选中的实现，无需再次查询 Heavy 的同名方法。
if grep -Eq 'jiang.sema.receiver.*@Heavy' "$work/supplied.ir"; then exit 1; fi
"$JIANGC" --dump-core -o "$work/supplied.core" test/rebuild/run/conformance_shadow.jiang
grep -Fq 'core.func.signature<@extend.1::@n,' "$work/supplied.core"
grep -Eq 'jiang.sema.member_set.*#jiang.sema.candidates<@Box.*@extend\.0.*@extend\.1' "$work/members.ir"
"$JIANGC" --function main --dump-resolution -o "$work/init.ir" test/rebuild/run/init_infer_explicit.jiang
grep -Eq 'jiang.sema.member_set.*#jiang.sema.candidates<@Box.*::@make>' "$work/init.ir"
"$JIANGC" --function main --dump-core -o "$work/members.core" "$members"
if grep -Eq 'jiang.sema.(resolution|pending|member)' "$work/members.core"; then exit 1; fi
"$JIANGC" --function choose --dump-core -o "$work/deferred.core" "$deferred"
"$JIANGC" --emit-llvm -o "$work/deferred.ll" "$deferred"
grep -Fq 'jiang.place.uninit()' "$work/deferred.sema"
grep -Fq 'core.mem.alloc()' "$work/deferred.core"
test "$(grep -c ' = alloca ' "$work/deferred.ll")" -eq 1
test "$(grep -c '  store ' "$work/deferred.ll")" -eq 2
if grep -Eq 'undef|poison|alloc_init' "$work/deferred.ll" "$work/deferred.core"; then exit 1; fi
if "$JIANGC" -o "$work/unsafe" test/rebuild/fail/deferred_partial.jiang 2>"$work/unsafe.err"; then exit 1; fi
grep -qx immutable_assignment_target "$work/unsafe.err"
test ! -e "$work/unsafe"

# 跨越位集合的边界，确保后续批次仍能识别未赋值的变量。
awk 'BEGIN {
  print "Int main() {"
  for (i = 0; i < 130; ++i) print "Int x" i ";"
  for (i = 0; i < 129; ++i) print "x" i " = 1;"
  print "return x63 + x64 + x127 + x128 + x129; }"
}' > "$work/batches.jiang"
if "$JIANGC" --check "$work/batches.jiang" 2>"$work/batches.err"; then exit 1; fi
grep -qx use_before_initialization "$work/batches.err"
sed 's/return x63/x129 = 38; return x63/' "$work/batches.jiang" > "$work/initialized.jiang"
"$JIANGC" --check "$work/initialized.jiang"

"$JIANGC" --emit-llvm -o "$work/loop.ll" test/rebuild/run/loop_slots.jiang
awk '/^bb[0-9]+:/ { entry = ($0 == "bb0:") }
     / = alloca / { if (!entry) exit 1; slots++ }
     END { if (slots != 2) exit 1 }' "$work/loop.ll"
"$JIANGC" --emit-llvm -o "$work/range.ll" test/rebuild/run/range.jiang
grep -Eq 'phi i(32|64) .*%bb[0-9]+.*%bb[0-9]+.*%bb[0-9]+' "$work/range.ll"
"$JIANGC" --emit-llvm -o "$work/unit.ll" test/rebuild/run/unit.jiang
grep -q 'call void' "$work/unit.ll"
grep -q 'ret void' "$work/unit.ll"
if grep -Eq '= call void|phi void' "$work/unit.ll"; then exit 1; fi
"$JIANGC" --dump-core -o "$work/integer.core" test/rebuild/run/integer_ops.jiang
"$JIANGC" --emit-llvm -o "$work/integer.ll" test/rebuild/run/integer_ops.jiang
grep -Fq 'core.func.trap(' "$work/integer.core"
grep -Fq 'core.arith.intcast(' "$work/integer.core"
for op in sdiv srem udiv urem ashr lshr shl and or xor trunc; do
  grep -Fq " = $op " "$work/integer.ll"
done

"$JIANGC" --dump-core -o "$work/float.core" test/rebuild/run/float_casts.jiang
"$JIANGC" --emit-llvm -o "$work/float.ll" test/rebuild/run/float_casts.jiang
grep -Fq 'core.arith.fconstant(' "$work/float.core"
grep -Fq 'core.arith.fpcast(' "$work/float.core"
grep -Fq 'core.arith.fcmp(' "$work/float.core"
for op in fpext fptrunc fptosi fptoui sitofp uitofp fneg fcmp; do
  grep -Fq " = $op " "$work/float.ll"
done
"$JIANGC" --emit-llvm -o "$work/floating.ll" test/rebuild/run/floating.jiang
grep -Fq ' = phi float ' "$work/floating.ll"
grep -Fq ' = fadd half ' "$work/floating.ll"
grep -Fq ' = fdiv double ' "$work/floating.ll"

# 同一输入的数值转换和按位解释需要经过不同操作。原始指针视图在 LLVM 发射时共用地址。
"$JIANGC" --dump-core -o "$work/bits.core" test/rebuild/run/float_bits.jiang
"$JIANGC" --dump-llvm -o "$work/bits.llvm" test/rebuild/run/float_bits.jiang
"$JIANGC" --emit-llvm -o "$work/bits.ll" test/rebuild/run/float_bits.jiang
grep -Fq 'core.arith.bitcast(' "$work/bits.core"
grep -Fq 'core.arith.fpcast(' "$work/bits.core"
grep -Fq 'llvm.bitcast(' "$work/bits.llvm"
grep -Fq ' = fptoui float ' "$work/bits.ll"
for t in half float double; do grep -Fq " = bitcast $t " "$work/bits.ll"; done
"$JIANGC" --dump-core -o "$work/view.core" test/rebuild/run/pointer_view.jiang
for op in pointer view read write; do grep -Fq "core.mem.$op(" "$work/view.core"; done
"$JIANGC" --emit-llvm -o "$work/view.ll" test/rebuild/run/pointer_view.jiang
grep -Fq ' = phi ptr ' "$work/view.ll"
"$JIANGC" --emit-llvm -o "$work/ptr.ll" test/rebuild/run/pointer_number.jiang
grep -Fq ' = ptrtoint ptr ' "$work/ptr.ll"
grep -Fq ' = inttoptr i' "$work/ptr.ll"

# 泛型体只暴露到 Jiang 层。每组实参只发射一次，模板内部的未使用调用不请求具体函数体。
src=test/rebuild/run/generic_function_recursive.jiang
"$JIANGC" --function left --dump-signatures -o "$work/generic.sig" "$src"
grep -Fq '!core.generic.type<@left::@T>' "$work/generic.sig"
"$JIANGC" --function left --dump-sema -o "$work/generic.sema" "$src"
grep -Fq 'jiang.sema.call(' "$work/generic.sema"
"$JIANGC" --dump-core -o "$work/generic.core" "$src"
test "$(grep -c '^core.func.func(' "$work/generic.core")" -eq 5
if grep -Eq 'jiang.sema.param|core[.]generic[.]' "$work/generic.core"; then exit 1; fi
"$JIANGC" --dump-core -o "$work/demand.core" test/rebuild/run/generic_function_demand.jiang
test "$(grep -c '^core.func.func(' "$work/demand.core")" -eq 2
if grep -Fq '@unused' "$work/demand.core"; then exit 1; fi

# 标量、单借用和双借用实例复用同一调用点。回到 AST 会为每个借用实例重做一次实参推导。
"$JIANGC" --dump-resolution -o "$work/relay.queries" test/rebuild/run/specialization_loans.jiang
test "$(grep -Fc 'jiang.sema.inferred_call() #core.generic.declaration<@pass,' "$work/relay.queries")" -eq 1
"$JIANGC" --dump-sema -o "$work/select.sema" test/rebuild/run/generic_function_life.jiang
grep -Eq '!jiang[.]ownership[.]shared<.* = jiang[.]ownership[.]move[(]' "$work/select.sema"

# 隐式传递在模板上仍检查移动。实例化后，临时访问重借用，局部绑定和显式转移消费原位置。
src=test/rebuild/run/specialization_exclusive.jiang
"$JIANGC" --dump-sema -o "$work/exclusive.sema" "$src"
grep -Eq '!core[.]generic[.]type<@send::@T> = jiang[.]ownership[.]move[(].* #jiang[.]ownership[.]implicit' "$work/exclusive.sema"
awk '
    /^jiang[.]sema[.]func/ {
        take = /@take::@instance/
        send = /@send::@instance/
        relay = /@relay::@instance/
    }
    (take || send || relay) && /#jiang[.]ownership[.]implicit/ { exit 1 }
    take && /jiang[.]ownership[.]move[(]/ { explicit++ }
    send && /jiang[.]ownership[.]reborrow_slot/ { borrow++ }
    relay && /jiang[.]ownership[.]move[(]/ { moved++ }
    relay && /jiang[.]ownership[.]reborrow_slot/ { forwarded++ }
    END { if (explicit != 2 || borrow != 2 || moved != 4 || forwarded != 2) exit 1 }
' "$work/exclusive.sema"
"$JIANGC" --dump-core -o "$work/exclusive.core" "$src"
if grep -Fq '#jiang.ownership.implicit' "$work/exclusive.core"; then exit 1; fi

# 整值转交给调用方或被调函数时无需清理。条件移出保留未选中参数的析构。
"$JIANGC" --dump-sema -o "$work/cleanup.sema" test/rebuild/run/specialization_cleanup.jiang
awk '
    /^jiang[.]sema[.]func/ {
        forward = /@(route|pass)::@instance/
        choose = /@pick::@instance/
        if (forward) count++
    }
    /jiang[.]ownership[.]heap_free/ {
        if (forward) redundant++
        if (choose) cleanup++
    }
    choose && /core[.]cf[.]cond_br/ { branches++ }
    END { exit !(count == 2 && !redundant && cleanup == 2 && branches == 1) }
' "$work/cleanup.sema"

# mixed 仅具体参数有标志。scoped 和 rounds 仅为混合出口保留标志，循环跳转直接清理。
"$JIANGC" --dump-sema -o "$work/exits.sema" test/rebuild/run/specialization_exits.jiang
awk '
    /^jiang[.]sema[.]func/ {
        selected = /@(route|mixed|scoped|rounds)::@instance/
        loop = /@rounds::@instance/
        if (selected) functions++
    }
    selected && /!core[.]arith[.]ui<1>.* = jiang[.]place[.]local/ { flags[functions]++ }
    loop && /core[.]cf[.]cond_br/ { branches++ }
    END {
        for (i = 1; i <= functions; i++) if (flags[i] != 1) exit 1
        exit !(functions == 4 && branches == 5)
    }
' "$work/exits.sema"

# 已移出的位置可直接重填。连续覆盖只有首次写入依赖入口状态，循环复用同一标志。
"$JIANGC" --dump-sema -o "$work/write.sema" test/rebuild/run/specialization_write.jiang
awk '
    /^jiang[.]sema[.]func/ {
        refill = /@refill::@instance/
        replace_value = /@replace::@instance/
        delayed = /@delayed::@instance/
        loop = /@loop::@instance/
    }
    /!core[.]arith[.]ui<1>.* = jiang[.]place[.]local/ {
        if (refill) redundant++
        if (replace_value) replaced++
        if (delayed) late++
        if (loop) carried++
    }
    refill && /jiang[.]ownership[.]heap_free/ { releases++ }
    END { exit !(!redundant && releases == 1 && replaced == 1 && late == 2 && carried == 1) }
' "$work/write.sema"

# 同一路径的重复投影共享一个存活标志。直接参数和嵌套字段的实例都应消除形参。
"$JIANGC" --dump-sema -o "$work/fields.sema" test/rebuild/run/specialization_fields.jiang
awk '
    /^jiang[.]sema[.]func/ {
        update = /@update::@instance/
        nested = /@nested::@instance/
        if (update) instances++
        if (nested) outer++
    }
    (update || nested) && /!core[.]generic[.]type/ { unresolved++ }
    /!core[.]arith[.]ui<1>.* = jiang[.]place[.]local/ {
        if (update) flags[instances]++
        if (nested) inner++
    }
    END { exit !(!unresolved && instances == 2 && flags[1] == 1 && flags[2] == 1 && outer == 1 && inner == 2) }
' "$work/fields.sema"

"$JIANGC" --dump-sema -o "$work/mixed.sema" test/rebuild/run/specialization_cleanup_order.jiang
awk '
    /^jiang[.]sema[.]func/ {
        replace = /@replace::@instance/
        nested = /@nested::@instance/
        transfer = /@transfer::@instance/
        reset = /@reset::@instance/
    }
    reset && /jiang[.]ownership[.]drop.*@Final::@instance[.][0-9]+::@deinit/ { destructor++ }
    /!core[.]arith[.]ui<1>.* = jiang[.]place[.]local/ {
        if (replace) whole++
        if (nested) inner++
        if (transfer) local++
        if (reset) outer++
    }
    END { exit !(whole == 3 && inner == 3 && local == 2 && outer == 1 && destructor == 1) }
' "$work/mixed.sema"

# 两个具体实例复用模板中同一处推导，局部记录没有出现在函数签名中。
"$JIANGC" --dump-resolution -o "$work/local-record.ir" test/rebuild/run/specialization_local_record.jiang
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@sink' "$work/local-record.ir")" -eq 1

# 局部写回和直接转交各有一处推导，实例化不应重新选择 sink。
"$JIANGC" --dump-resolution -o "$work/record-result.ir" test/rebuild/run/specialization_record_result.jiang
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@sink' "$work/record-result.ir")" -eq 2

# 通过借用检查后消除只用来转交初值的地址，取址和投影仍需实际存储。
"$JIANGC" --dump-core -o "$work/promote.core" test/rebuild/run/nominal_return.jiang
grep -Fq 'core.aggregate.pack(%0)' "$work/promote.core"
if grep -Eq 'core[.]mem[.](alloc_init|take|load)[(]' "$work/promote.core"; then exit 1; fi
"$JIANGC" --dump-core -o "$work/borrowed.core" test/rebuild/run/nominal_borrow.jiang
test "$(grep -c 'core[.]mem[.]alloc_init(' "$work/borrowed.core")" -eq 2

# 数组与拥有型切片共享模板推导，初值和拥有者必须绑定到同一具体哨兵。
"$JIANGC" --dump-resolution -o "$work/storage.ir" test/rebuild/run/specialization_storage.jiang
"$JIANGC" --dump-resolution -o "$work/extent.ir" test/rebuild/run/specialization_extent.jiang
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@read' "$work/storage.ir")" -eq 1
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@read' "$work/extent.ir")" -eq 2
"$JIANGC" --dump-core -o "$work/storage.core" test/rebuild/run/specialization_storage.jiang
for value in 0 17 23 42; do
    test "$(grep -c "bits($value)> = core[.]aggregate[.]pack(" "$work/storage.core")" -eq 1
    test "$(grep -c "bits($value)> = core[.]mem[.]heap_alloc(" "$work/storage.core")" -eq 1
done

# 局部常量先后决定布局。两个实例共用模板推导，保留不同的拥有者哨兵。
"$JIANGC" --dump-resolution -o "$work/local.ir" test/rebuild/run/specialization_local_layout.jiang
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@read' "$work/local.ir")" -eq 1
"$JIANGC" --dump-core -o "$work/local.core" test/rebuild/run/specialization_local_layout.jiang
for value in 16 24; do
    test "$(grep -c "bits($value)> = core[.]mem[.]heap_alloc(" "$work/local.core")" -eq 1
done

# 数组布局只存在于求值区域。两个实例共享定义检查，各自读取已绑定的哨兵。
src=test/rebuild/run/specialization_region_inputs.jiang
"$JIANGC" --dump-resolution -o "$work/region-inputs.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@read,' "$work/region-inputs.ir")" -eq 1
"$JIANGC" --dump-core -o "$work/region-inputs.core" "$src"
if grep -Fq '!core.aggregate.array<' "$work/region-inputs.core"; then exit 1; fi

# 带借用的数组按具体下标分别检查，动态投影继续保留 SSA 输入。
src=test/rebuild/run/specialization_array_loans.jiang
"$JIANGC" --dump-resolution -o "$work/array-loans.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@read' "$work/array-loans.ir")" -eq 1
"$JIANGC" --dump-sema -o "$work/array-loans.sema" "$src"
grep -Eq 'jiang[.]place[.]field[(].*#core[.]aggregate[.]index<1>' "$work/array-loans.sema"
grep -Eq 'jiang[.]place[.]index[(].*[)]$' "$work/array-loans.sema"

# 长度参数只控制循环次数，模板中保留一份元素析构，不释放数组自身。
src=test/rebuild/run/specialization_array_drop.jiang
"$JIANGC" --dump-resolution -o "$work/array-drop.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@read' "$work/array-drop.ir")" -eq 1
"$JIANGC" --function drop --dump-sema -o "$work/array-drop.sema" "$src"
test "$(grep -Fc 'jiang.ownership.drop(' "$work/array-drop.sema")" -eq 1
grep -Fq 'jiang.place.index(' "$work/array-drop.sema"
grep -Fq '@drop::@N' "$work/array-drop.sema"
if grep -Fq 'jiang.ownership.heap_free(' "$work/array-drop.sema"; then exit 1; fi

# 元素形参的清理在绑定后决定。三个模板各推导一次，字段的条件移动保留至具体实例。
src=test/rebuild/run/specialization_array_element.jiang
"$JIANGC" --dump-resolution -o "$work/array-element.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@read' "$work/array-element.ir")" -eq 3
"$JIANGC" --function drop --dump-sema -o "$work/array-element.sema" "$src"
grep -Fq '@drop::@T' "$work/array-element.sema"
if grep -Fq 'jiang.ownership.drop(' "$work/array-element.sema"; then exit 1; fi

# 复合元素的布局按依赖绑定，三个定义的内部调用各推导一次。
src=test/rebuild/run/specialization_array_composite.jiang
"$JIANGC" --dump-resolution -o "$work/array-composite.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/array-composite.ir")" -eq 3

src=test/rebuild/run/specialization_array_composite_drop.jiang
"$JIANGC" --dump-resolution -o "$work/array-composite-drop.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/array-composite-drop.ir")" -eq 1

# 记录构造、借用、字段覆盖和自定义析构共享同一份已检查的参数化定义。
src=test/rebuild/run/specialization_heap_fields.jiang
"$JIANGC" --dump-resolution -o "$work/heap-fields.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/heap-fields.ir")" -eq 1

# 固定字段和实参字段交错出现时，复用同一模板并按实际字段顺序析构。
src=test/rebuild/run/specialization_mixed_fields.jiang
"$JIANGC" --dump-resolution -o "$work/mixed-fields.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/mixed-fields.ir")" -eq 1

# 切片与可变引用各有一个模板，投影到嵌套字段后仍只推导一次。
"$JIANGC" --dump-resolution -o "$work/projected-fields.ir" test/rebuild/run/specialization_projected_fields.jiang
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/projected-fields.ir")" -eq 2

# 堆上记录和局部句柄分别检查。每个模板只推导一次，析构义务在下降到 Core 前完成。
for sample in box_cleanup box_payload owner_dealloc; do
    src="test/rebuild/run/specialization_$sample.jiang"
    expected=2
    if [ "$sample" = owner_dealloc ]; then expected=1; fi
    "$JIANGC" --dump-resolution -o "$work/$sample.ir" "$src"
    test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/$sample.ir")" -eq "$expected"
    "$JIANGC" --dump-sema -o "$work/$sample.sema" "$src"
    grep -Fq 'jiang.sema.destroy(' "$work/$sample.sema"
    "$JIANGC" --dump-core -o "$work/$sample.core" "$src"
    if grep -Fq 'jiang.sema.destroy(' "$work/$sample.core"; then exit 1; fi
done

# 局部构造器的部分标注在模板内推导，两个外层函数各推导一次。
src=test/rebuild/run/specialization_inferred_record.jiang
"$JIANGC" --dump-resolution -o "$work/inferred-record.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/inferred-record.ir")" -eq 2

# 具体扩展覆盖泛型目标时只重选成员，方法自身的类型实参也只推导一次。
for item in priority method labels defaults result cycle effects unsafe cleanup loop deferred aggregate mixed selection transfer owner loans shape shape_owner \
    ranks overloads method_overload method_explicit method_mixed method_priority method_constraint method_single integer integer_layout \
    float explicit_integer explicit_float; do
    src="test/rebuild/run/specialization_extension_$item.jiang"
    "$JIANGC" --dump-resolution -o "$work/extension-$item.ir" "$src"
    test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/extension-$item.ir")" -eq 1
done
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@score' "$work/extension-method.ir")" -eq 1
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@note' "$work/extension-deferred.ir")" -eq 2
"$JIANGC" --dump-sema -o "$work/extension-bound.ir" test/rebuild/run/specialization_extension_deferred.jiang
awk '
    /^jiang[.]sema[.]func/ { template = /signature<@use,/ }
    /jiang[.]sema[.]default_argument/ { if (!template) exit 1; count++ }
    END { if (count != 4) exit 1 }
' "$work/extension-bound.ir"
"$JIANGC" --dump-core -o "$work/extension-bound.core" test/rebuild/run/specialization_extension_deferred.jiang
if grep -q 'jiang[.]sema[.]default_argument' "$work/extension-bound.core"; then exit 1; fi
grep -q 'jiang[.]sema[.]selected_call().*@count' "$work/extension-priority.ir"

# 默认实参的查询由调用方模板持有，实际副作用仍在每个省略参数的位置发生。
src=test/rebuild/run/specialization_defaults.jiang
"$JIANGC" --dump-resolution -o "$work/defaults.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/defaults.ir")" -eq 2
"$JIANGC" --dump-sema -o "$work/defaults.sema" "$src"
test "$(grep -c 'jiang[.]sema[.]comptime_read()' "$work/defaults.sema")" -eq 4
"$JIANGC" --dump-core -o "$work/defaults.core" "$src"
test "$(grep -c 'core[.]func[.]call(.*@next' "$work/defaults.core")" -eq 4

# 默认实参中的局部取址不能触发整个调用方的重新推导。
src=test/rebuild/run/specialization_default_borrow.jiang
"$JIANGC" --dump-resolution -o "$work/default-borrow.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/default-borrow.ir")" -eq 1

# 方法表、闭包和连续存储操作的实例依赖由模板持有，不能重复推导外围函数。
for item in table lambda contiguous; do
    src="test/rebuild/run/specialization_default_$item.jiang"
    "$JIANGC" --dump-resolution -o "$work/default-$item.ir" "$src"
    test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/default-$item.ir")" -eq 1
done

# 两个声明的独立验证区域和一个省略实参的调用点各推导一次。
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@width' "$work/default-borrow.ir")" -eq 3
src=test/rebuild/run/specialization_default_regions.jiang
"$JIANGC" --dump-resolution -o "$work/default-regions.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@width' "$work/default-regions.ir")" -eq 1

# 借用形参绑定裸切片时，其他形参仍可查询布局。裸切片自身没有可用布局。
src=test/rebuild/run/specialization_signature_view.jiang
"$JIANGC" --dump-resolution -o "$work/signature-view.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/signature-view.ir")" -eq 2
src=test/rebuild/fail/specialization_callback_layout.jiang
if "$JIANGC" --check "$src" 2>"$work/view-layout.err"; then exit 1; fi
grep -Fxq "$src:6:12" "$work/view-layout.err"

# 取址目标变化只重新推导消费该借用的调用，三个外围模板各推导一次。
src=test/rebuild/run/specialization_reborrow.jiang
"$JIANGC" --dump-resolution -o "$work/reborrow.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/reborrow.ir")" -eq 3
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@width,' "$work/reborrow.ir")" -eq 4

# 泛型读取的是原始参数值。两种绑定各推导一次，代入句柄也不重查函数体。
src=test/rebuild/run/specialization_slot_read.jiang
"$JIANGC" --dump-resolution -o "$work/slot-read.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/slot-read.ir")" -eq 2

# 引用和切片收窄权限后复用同一模板，保留每次显式重借用。
src=test/rebuild/run/specialization_narrow.jiang
"$JIANGC" --dump-resolution -o "$work/narrow.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/narrow.ir")" -eq 1
"$JIANGC" --dump-sema -o "$work/narrow.sema" "$src"
test "$(grep -c 'jiang[.]ownership[.]reborrow_slice(' "$work/narrow.sema")" -eq 2

# 同一签名的显式调用保留绑定，两次推导调用共享重借用后的答案。
src=test/rebuild/run/specialization_reborrow_mixed.jiang
"$JIANGC" --dump-resolution -o "$work/reborrow-mixed.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/reborrow-mixed.ir")" -eq 1
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@size,' "$work/reborrow-mixed.ir")" -eq 3
"$JIANGC" --dump-core -o "$work/reborrow-mixed.core" "$src"
test "$(grep -c 'core[.]func[.]call(.*@size' "$work/reborrow-mixed.core")" -eq 6

# 每个实例的四次调用只需分别推导共享和独占两种签名，外围模板只检查一次。
src=test/rebuild/run/specialization_permissions.jiang
"$JIANGC" --dump-resolution -o "$work/permissions.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/permissions.ir")" -eq 1
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@use,' "$work/permissions.ir")" -eq 8
"$JIANGC" --dump-core -o "$work/permissions.core" "$src"
test "$(grep -c 'core[.]func[.]call(.*@use' "$work/permissions.core")" -eq 8

# 同一调用的两个输入都发生变化，保留前一个输入已绑定的权限。
src=test/rebuild/run/specialization_permissions_pair.jiang
"$JIANGC" --dump-resolution -o "$work/permissions-pair.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/permissions-pair.ir")" -eq 1
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@pair,' "$work/permissions-pair.ir")" -eq 4

# 两个只用于取址的参数各投影一次，分支可能改写的参数继续从槽读取。
"$JIANGC" --dump-sema -o "$work/permissions-pair.sema" "$src"
test "$(grep -Fc 'jiang.ownership.deref(' "$work/permissions-pair.sema")" -eq 2
if grep -Fq 'jiang.ownership.reborrow_slot(' "$work/permissions-pair.sema"; then exit 1; fi
# 捕获与普通取址共享参数投影，借用本身仍在各自的使用点创建。
src=test/rebuild/run/specialization_closure_slot.jiang
"$JIANGC" --dump-sema -o "$work/capture-slot.sema" "$src"
awk '
    /^jiang[.]sema[.]func/ { bound = /@f::@instance/ }
    bound && /jiang[.]ownership[.]deref[(]%0[)]/ { projections++ }
    bound && /jiang[.]ownership[.]reborrow_slot|jiang[.]place[.]parameter/ { exit 1 }
    END { if (projections != 1) exit 1 }
' "$work/capture-slot.sema"
src=test/rebuild/run/specialization_parameter_rebind.jiang
"$JIANGC" --dump-sema -o "$work/rebind.sema" "$src"
grep -Fq 'jiang.ownership.reborrow_slot(' "$work/rebind.sema"

# 三个模板调用点，两个需要重借用的实例各有两种签名。每个实例仍保留三个调用。
src=test/rebuild/run/specialization_reborrow_calls.jiang
"$JIANGC" --dump-resolution -o "$work/reborrow-calls.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/reborrow-calls.ir")" -eq 1
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@widths' "$work/reborrow-calls.ir")" -eq 7
"$JIANGC" --dump-core -o "$work/reborrow-calls.core" "$src"
test "$(grep -c 'core[.]func[.]call(.*@widths' "$work/reborrow-calls.core")" -eq 9

# 引用写入、切片写入及数组投影只在模板中各推导一次，析构顺序由同一用例在编译期和运行期验证。
src=test/rebuild/run/specialization_borrowed_array.jiang
"$JIANGC" --dump-resolution -o "$work/borrowed-array.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@read' "$work/borrowed-array.ir")" -eq 3
# 静态移动路径复用模板中的方法选择，实例直接调用约束提供的实现。
if grep -Fq '#jiang.sema.supplied<@extend.0>' "$work/borrowed-array.ir"; then exit 1; fi
"$JIANGC" --dump-core -o "$work/borrowed-array.core" "$src"
grep -Fq 'core.func.signature<@extend.0::@tag,' "$work/borrowed-array.core"

# 三种部分移动只推导一次。实例化比较操作保留模板选中的协议，省去对接收者的重复查询。
src=test/rebuild/run/specialization_partial_array.jiang
"$JIANGC" --dump-resolution -o "$work/partial-array.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@read' "$work/partial-array.ir")" -eq 3
if grep -Fq '#jiang.sema.supplied<@extend.0>' "$work/partial-array.ir"; then exit 1; fi
"$JIANGC" --dump-core -o "$work/partial-array.core" "$src"
grep -Fq 'core.func.signature<@extend.0::@tag,' "$work/partial-array.core"

# 常量读写和哨兵读取消去检查，两个动态下标各保留一条越界路径。
"$JIANGC" --dump-sema -o "$work/bounds.sema" test/rebuild/run/specialization_bounds.jiang
"$JIANGC" --dump-core -o "$work/bounds.core" test/rebuild/run/specialization_bounds.jiang
test "$(grep -c 'jiang[.]sema[.]check_index(.*bounds<!jiang[.]sema[.]array' "$work/bounds.sema")" -eq 5
test "$(grep -c 'jiang[.]sema[.]check_index' "$work/bounds.core")" -eq 0
test "$(grep -c 'core[.]mem[.]field(' "$work/bounds.core")" -eq 2
test "$(grep -c 'core[.]cf[.]cond_br(' "$work/bounds.core")" -eq 3

# 同一模板保留一次调用推导，具体调用的返回视图按哨兵实参隔离。
"$JIANGC" --dump-resolution -o "$work/sentinel.ir" test/rebuild/run/specialization_sentinel.jiang
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@read' "$work/sentinel.ir")" -eq 1
"$JIANGC" --dump-sema -o "$work/sentinel.sema" test/rebuild/run/specialization_sentinel.jiang
for value in 17 23; do
    test "$(grep -c "bits($value)> = jiang[.]sema[.]call.*@mark::@instance" "$work/sentinel.sema")" -eq 1
done

"$JIANGC" --function width --dump-sema -o "$work/width.sema" test/rebuild/run/generic_function_layout.jiang
grep -Fq 'core.generic.layout(' "$work/width.sema"
test "$(grep -c 'jiang.sema.comptime_read(' "$work/width.sema")" -eq 2
test "$(grep -c '^jiang.sema.comptime(' "$work/width.sema")" -eq 2
"$JIANGC" --dump-core -o "$work/width.core" test/rebuild/run/generic_function_layout.jiang
if grep -Fq 'core.generic.layout(' "$work/width.core"; then exit 1; fi

# 运算符和显式需求调用共用比较操作。整数比较下降为内建操作，记录比较选择声明的方法。
src=test/rebuild/run/equality_dispatch.jiang
"$JIANGC" --function same --dump-sema -o "$work/equality.sema" "$src"
test "$(grep -c 'jiang[.]sema[.]equal(.*#jiang[.]sema[.]dispatch<1, 0>' "$work/equality.sema")" -eq 2
"$JIANGC" --dump-core -o "$work/equality.core" "$src"
test "$(grep -c '^core.func.func(.*@same::@instance' "$work/equality.core")" -eq 2
test "$(grep -c 'core.func.call(.*@Key::@equal' "$work/equality.core")" -eq 2
if grep -Fq '@same::@T' "$work/equality.core"; then exit 1; fi

# 一个模板分别绑定标量、记录、数组和可选值。独立的调用只在声明处推导一次。
src=test/rebuild/run/specialization_equality.jiang
"$JIANGC" --dump-resolution -o "$work/equal.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@read' "$work/equal.ir")" -eq 1
"$JIANGC" --dump-core -o "$work/equal.core" "$src"
test "$(grep -c '^core.func.func(.*@same::@instance' "$work/equal.core")" -eq 4
if grep -Fq 'jiang.sema.equal(' "$work/equal.core"; then exit 1; fi

# 两个整数实例共用标量比较。记录实例仍通过用户方法比较。
src=test/rebuild/run/specialization_scalar_equal.jiang
"$JIANGC" --dump-sema -o "$work/scalar-equal.sema" "$src"
test "$(grep -c 'jiang[.]sema[.]equal(.*#jiang[.]sema[.]dispatch<1, 1>' "$work/scalar-equal.sema")" -eq 1
"$JIANGC" --dump-core -o "$work/scalar-equal.core" "$src"
test "$(grep -c '^core.func.func(.*@same::@instance' "$work/scalar-equal.core")" -eq 3
test "$(grep -c 'core.func.call(.*@Key::@equal' "$work/scalar-equal.core")" -eq 2
# 两个标量实例都可以直接读取 SSA 参数，记录实参仍通过共享引用传给 equal。
test "$(grep -Fc 'core.arith.cmpi(%0, %1)' "$work/scalar-equal.core")" -eq 2
"$JIANGC" --emit-llvm -o "$work/scalar-equal.ll" "$src"
test "$(grep -Ec '^define internal i1 @\.jiang\.f[0-9]+[(]i64 ' "$work/scalar-equal.ll")" -eq 1

# 仅通过地址使用固定对象的函数和求值区域都只推导一次。每个区域仍按具体类型求值。
src=test/rebuild/run/specialization_pinned_owner.jiang
"$JIANGC" --dump-resolution -o "$work/pinned-owner.calls" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/pinned-owner.calls")" -eq 1
src=test/rebuild/run/specialization_address.jiang
"$JIANGC" --dump-resolution -o "$work/address.calls" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@read' "$work/address.calls")" -eq 3
src=test/rebuild/run/specialization_address_region.jiang
"$JIANGC" --dump-resolution -o "$work/address-region.calls" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@read' "$work/address-region.calls")" -eq 1
"$JIANGC" --dump-comptime -o "$work/address-region.ir" "$src"
for item in Pin Token; do
  grep -q "core[.]mem[.]ptr<.*@${item},.*core[.]mem[.]pointer_null()" "$work/address-region.ir"
done

# 定长数组和裸指针字段各有两个实例，两个定义各推导一次。
src=test/rebuild/run/specialization_field_layout.jiang
"$JIANGC" --dump-resolution -o "$work/field-layout.calls" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/field-layout.calls")" -eq 2

# 同内容的后缀和字面量共享实例。嵌套常量的每个静态切片仍经过借用检查。
src=test/rebuild/run/specialization_static_bytes.jiang
"$JIANGC" --dump-resolution -o "$work/static-bytes.calls" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/static-bytes.calls")" -eq 1
"$JIANGC" --dump-sema -o "$work/static-bytes.sema" "$src"
test "$(grep -c '^jiang[.]sema[.]func().*@value::@instance' "$work/static-bytes.sema")" -eq 3
awk '/^jiang[.]sema[.]func/ { active = /@value::@instance/ }
     /^}/ { active = 0 }
     active && /jiang[.]ownership[.]borrow_slice[(]/ { count++ }
     END { exit count != 5 }' "$work/static-bytes.sema"

# 重绑标签与载荷后，函数体内的调用只在定义时推导一次。
for item in layout drop tag; do
    src="test/rebuild/run/specialization_enum_$item.jiang"
    "$JIANGC" --dump-resolution -o "$work/enum-$item.calls" "$src"
    test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/enum-$item.calls")" -eq 1
done

# 模板实例的存储错误指向定义中的元素或数组，不能落到实例调用处。
for pair in array_borrow:10:17 buffer_borrow:8:20 record_alloc:8:17 first_read:11:17 alloc_order:9:21; do
    src="test/rebuild/fail/specialization_raw_${pair%%:*}.jiang"
    if "$JIANGC" --check "$src" 2>"$work/raw.err"; then exit 1; fi
    grep -Fxq "$src:${pair#*:}" "$work/raw.err"
done

# 裸指针读写在模板中保留，绑定后验证具体元素。嵌套调用和编译期区域均只推导一次。
for item in combined forward region buffer composite address first; do
    src="test/rebuild/run/specialization_raw_$item.jiang"
    "$JIANGC" --dump-resolution -o "$work/raw-$item.calls" "$src"
    test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/raw-$item.calls")" -eq 1
done
"$JIANGC" --dump-core -o "$work/raw-combined.core" test/rebuild/run/specialization_raw_combined.jiang
for op in read write; do
    test "$(grep -Fc "core.mem.$op(" "$work/raw-combined.core")" -eq 3
done

# 下标、区间及拥有切片的约束在绑定后核对。移动和显式释放不能引入额外析构。
for item in index range owner drop; do
    src="test/rebuild/run/specialization_projection_$item.jiang"
    "$JIANGC" --dump-resolution -o "$work/projection-$item.calls" "$src"
    test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/projection-$item.calls")" -eq 1
done
"$JIANGC" --dump-core -o "$work/projection-drop.core" test/rebuild/run/specialization_projection_drop.jiang
if grep -Fq 'jiang.sema.destroy(' "$work/projection-drop.core"; then exit 1; fi

# 直接比较保留原来的两个位置。标量实例没有额外的共享借用和跳转。
"$JIANGC" --dump-sema -o "$work/simple-equal.ir" test/rebuild/run/equality_unbound.jiang
sed -n '/^jiang[.]sema[.]func(.*@same::@instance/,/^}/p' "$work/simple-equal.ir" > "$work/simple-instance.ir"
test "$(grep -c 'jiang[.]ownership[.]deref(' "$work/simple-instance.ir")" -eq 2
test "$(grep -c '^  \^bb' "$work/simple-instance.ir")" -eq 1
if grep -Fq 'jiang.ownership.borrow(' "$work/simple-instance.ir"; then exit 1; fi

# 比较和析构共享模板，实例化只展开待定操作。
src=test/rebuild/run/specialization_destroy.jiang
"$JIANGC" --function dispose --dump-sema -o "$work/destroy.ir" "$src"
test "$(grep -c 'jiang[.]sema[.]destroy(' "$work/destroy.ir")" -eq 1
"$JIANGC" --dump-resolution -o "$work/destroy.calls" "$src"
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@read' "$work/destroy.calls")" -eq 2
"$JIANGC" --dump-core -o "$work/destroy.core" "$src"
test "$(grep -c '^core.func.func(.*@dispose::@instance' "$work/destroy.core")" -eq 2
if grep -Eq 'jiang[.]sema[.](destroy|equal)\(' "$work/destroy.core"; then exit 1; fi

# 抽象方法只在模板中保留需求符号。实例化后各调用必须指向实际接收者的方法。
src=test/rebuild/run/trait_dispatch.jiang
"$JIANGC" --function read --dump-sema -o "$work/trait.sema" "$src"
grep -q 'jiang.sema.call(.*@read::@T::@get' "$work/trait.sema"
"$JIANGC" --dump-core -o "$work/trait.core" "$src"
test "$(grep -c '^core.func.func(.*@read::@instance' "$work/trait.core")" -eq 2
test "$(grep -c 'core.func.call(.*@Left::@get' "$work/trait.core")" -eq 1
test "$(grep -c 'core.func.call(.*@Right::@get' "$work/trait.core")" -eq 1
if grep -Eq '@read::@T|[.]bound[.]|jiang.sema.param|core[.]generic[.]' "$work/trait.core"; then exit 1; fi

# 两个模块在同一接收者上采用不同的私有实现，转发与嵌套的条件扩展分别保留对应实例。
src=test/rebuild/run/conformance_modules.jiang
"$JIANGC" --dump-core -o "$work/conformance.core" "$src"
test "$(grep -c '^core.func.func(.*@read::@instance' "$work/conformance.core")" -eq 4
test "$(grep -c '^core.func.func(.*@relay::@instance' "$work/conformance.core")" -eq 4
test "$(grep -c '^core.func.func(.*@borrow::@instance' "$work/conformance.core")" -eq 2
if grep -Eq '[.]bound[.]|jiang.sema.param|core[.]generic[.]' "$work/conformance.core"; then exit 1; fi

# 未显式绑定的关联类型由各接收者分别确定。具体布局必须在进入公共方言前就绪。
for name in assoc_unbound specialization_projection; do
    "$JIANGC" --dump-resolution -o "$work/$name.ir" "test/rebuild/run/$name.jiang"
    test "$(grep -c 'jiang[.]sema[.]inferred_call().*@width' "$work/$name.ir")" -eq 2
done
for name in specialization_iterator specialization_iterator_drop; do
    "$JIANGC" --dump-resolution -o "$work/$name.ir" "test/rebuild/run/$name.jiang"
    test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/$name.ir")" -eq 1
done

src=test/rebuild/run/assoc_unbound.jiang
"$JIANGC" --dump-core -o "$work/projections.core" "$src"
test "$(grep -c '^core.func.func(.*@width::@instance' "$work/projections.core")" -eq 2
grep -q '^core.func.func(.*@width::@instance.*!core.arith.ui<8>' "$work/projections.core"
grep -q '^core.func.func(.*@width::@instance.*!core.arith.ui<64>' "$work/projections.core"
if grep -Eq 'projection[.]|jiang.sema.param|core[.]generic[.]' "$work/projections.core"; then exit 1; fi

# 切换到序列时复用循环体。普通调用和循环各推导一次，多个循环也只检查一次定义。
for name in array dispatch control slice element owner callback indexed; do
    src="test/rebuild/run/specialization_contiguous_$name.jiang"
    "$JIANGC" --dump-resolution -o "$work/contiguous-$name.ir" "$src"
    "$JIANGC" --dump-core -o "$work/contiguous-$name.core" "$src"
    if grep -Eq '[.]bound[.]|core[.]generic[.]|unsized_array' "$work/contiguous-$name.core"; then exit 1; fi
done
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/contiguous-array.ir")" -eq 1
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/contiguous-dispatch.ir")" -eq 2
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/contiguous-control.ir")" -eq 1

# 只读和独占入口各检查一次，Element 和拥有者清理都由实参绑定。
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/contiguous-slice.ir")" -eq 2
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@width' "$work/contiguous-element.ir")" -eq 1
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/contiguous-owner.ir")" -eq 4
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/contiguous-callback.ir")" -eq 2

# 两个循环沿用同一模板。绑定后数组和切片都按原位置访问，不经过裸指针。
test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/contiguous-indexed.ir")" -eq 1
grep -Fq 'core.mem.index(' "$work/contiguous-indexed.core"
grep -Fq 'core.mem.slice_index(' "$work/contiguous-indexed.core"
if grep -Fq 'core.mem.pointer_index(' "$work/contiguous-indexed.core"; then exit 1; fi

# 三次调用共用两个常量实例，关联等式在语义阶段完成校验。
src=test/rebuild/run/associated_const_generic.jiang
"$JIANGC" --dump-core -o "$work/associated.core" "$src"
test "$(grep -c '^core.func.func(.*@read::@instance' "$work/associated.core")" -eq 2
test "$(grep -c 'core.func.call(.*@read::@instance' "$work/associated.core")" -eq 3
if grep -q 'jiang[.]sema[.]' "$work/associated.core"; then exit 1; fi

# 子 Trait 对嵌套投影施加的等式可用于抽象调用，实例化后两个调用均指向具体方法。
src=test/rebuild/run/refine_nested.jiang
"$JIANGC" --function read --dump-sema -o "$work/refine.sema" "$src"
grep -q 'jiang.sema.call(.*@read::@T::@projection[.].*::@value[.]bound' "$work/refine.sema"
"$JIANGC" --dump-core -o "$work/refine.core" "$src"
grep -q 'core.func.call(.*@B::@child,' "$work/refine.core"
grep -q 'core.func.call(.*@A::@value,' "$work/refine.core"
if grep -Eq 'projection[.]|[.]bound[.]|jiang[.]sema[.]' "$work/refine.core"; then exit 1; fi

# 泛型需求先绑定接收者，再把方法实参转交实现。直接调用和泛型转发共享具体实例。
src=test/rebuild/run/require_dispatch.jiang
"$JIANGC" --function read --dump-sema -o "$work/require.sema" "$src"
grep -q 'jiang.sema.call(.*@read::@K::@span[.]bound.*::@instance' "$work/require.sema"
"$JIANGC" --dump-core -o "$work/require.core" "$src"
test "$(grep -c '^core.func.func(.*@Left::@span::@instance' "$work/require.core")" -eq 1
test "$(grep -c 'core.func.call(.*@Left::@span::@instance' "$work/require.core")" -eq 2
test "$(grep -c 'core.func.call(.*@Right::@span::@instance' "$work/require.core")" -eq 1
if grep -Eq '@read::@K|[.]bound[.]|jiang.sema.param|core[.]generic[.]' "$work/require.core"; then exit 1; fi

# 编译器在源码目录外也能按需加载核心源码。整数派发不应带入浮点转换和抽象需求。
src=test/rebuild/run/hash_dispatch.jiang
"$JIANGC" --function feed --dump-sema -o "$work/hash.sema" "$src"
grep -q 'jiang.sema.call(.*@feed::@T::@hash[.]bound' "$work/hash.sema"
cp "$src" "$work/hash.jiang"
compiler="$(cd "$(dirname "$JIANGC")" && pwd)/jiangc"
(cd "$work" && "$compiler" --dump-core -o hash.core hash.jiang)
for scalar in Int UInt16 Bool; do
    test "$(grep -c "^core.func.func(.*@$scalar::@hash::@instance" "$work/hash.core")" -eq 1
done
if grep -Eq '@to_bits|[.]bound[.]|jiang.sema.param|core[.]generic[.]' "$work/hash.core"; then exit 1; fi
"$JIANGC" --dump-core -o "$work/shadow.core" test/rebuild/run/hash_shadow.jiang
if grep -Eq '@to_bits|@hash::|@write' "$work/shadow.core"; then exit 1; fi

# 扩展目标和方法各绑定一次。显式、隐式调用复用同一方法，未选中的泛型扩展不发射。
"$JIANGC" --dump-core -o "$work/extension.core" test/rebuild/run/extension_generic.jiang
test "$(grep -c '^core.func.func(.*@extend[.].*::@instance.*::@pick::@instance' "$work/extension.core")" -eq 1
test "$(grep -c 'core.func.call(.*::@pick::@instance' "$work/extension.core")" -eq 2
"$JIANGC" --dump-core -o "$work/specialized.core" test/rebuild/run/extension_specialized.jiang
test "$(grep -c '^core.func.func(.*::@instance.*::@offset' "$work/specialized.core")" -eq 1
test "$(grep -c 'core.func.call(.*::@instance.*::@offset' "$work/specialized.core")" -eq 1
if grep -Eq '@unused|jiang.sema.param|core[.]generic[.]' "$work/specialized.core"; then exit 1; fi

# 外围函数、闭包体、裸函数和适配表独立绑定。每个辅助调用只在检查模板时推导一次。
for kind in capture evaluation transfer adapter cleanup implicit reborrow explicit pointer view indirect callback shared; do
    src="test/rebuild/run/specialization_closure_$kind.jiang"
    "$JIANGC" --dump-resolution -o "$work/closure-$kind.calls" "$src"
    names=marker
    expected_calls=1
    if [ "$kind" = implicit ] || [ "$kind" = reborrow ] || [ "$kind" = pointer ]; then expected_calls=2; fi
    if [ "$kind" = explicit ] || [ "$kind" = view ]; then names="marker inner"; expected_calls=3; fi
    if [ "$kind" = cleanup ]; then expected_calls=4; fi
    if [ "$kind" = indirect ]; then expected_calls=2; fi
    if [ "$kind" = callback ]; then names="marker inner leaf"; fi
    if [ "$kind" = capture ]; then names="outer inner direct"; fi
    for name in $names; do
        test "$(grep -c "jiang[.]sema[.]inferred_call().*@$name" "$work/closure-$kind.calls")" -eq "$expected_calls"
    done
    if [ "$kind" = explicit ]; then
        "$JIANGC" --dump-sema -o "$work/closure-explicit.sema" "$src"
        # 两次调用使用独立的临时借用，不能移出父切片或复用上次的实参。
        awk '
            /^jiang[.]sema[.]func/ { delete loans }
            /jiang[.]ownership[.]reborrow_slice[(]/ { sub(/:$/, "", $1); loans[$1] = 1 }
            /jiang[.]sema[.]call[(].*@observe::@instance/ {
                arg = $0
                sub(/^.*jiang[.]sema[.]call[(]/, "", arg)
                sub(/[)].*$/, "", arg)
                if (!(arg in loans)) exit 1
                delete loans[arg]
                calls++
            }
            END { if (calls != 2) exit 1 }
        ' "$work/closure-explicit.sema"
    fi
    if [ "$kind" = view ]; then
        "$JIANGC" --dump-sema -o "$work/closure-view.sema" "$src"
        grep -Eq 'jiang[.]sema[.]call.*@pair::@instance.*!jiang[.]ownership[.]shared<.*!jiang[.]ownership[.]exclusive<' "$work/closure-view.sema"
    fi
    "$JIANGC" --dump-core -o "$work/closure-$kind.core" "$src"
    if [ "$kind" = view ]; then
        # 只读的临时重借用槽在 Core 已提升为入口参数。
        awk '
            /^core[.]func[.]func/ { bound = /@mixed::@instance/ }
            bound && /core[.]func[.]call_indirect[(].*, %1[)]/ { forwarded++ }
            END { if (forwarded != 1) exit 1 }
        ' "$work/closure-view.core"
    fi
    if grep -Eq 'jiang[.]sema[.]method_table[(]|!core[.]generic[.]type<|!jiang[.]ownership[.]capture(_mut)?<' "$work/closure-$kind.core"; then exit 1; fi
done
test "$(grep -Fc 'global() #core.mem.binding<@closure.table.raw.' "$work/closure-adapter.core")" -eq 2
test "$(grep -Ec '^core[.]func[.]func[(][)].*@builtin[.]FnOnce::.*::@deinit' "$work/closure-transfer.core")" -eq 4

# 泛型闭包只为具体签名生成析构函数。栈上和堆上的一次性闭包各有一个入口。
for stage in core llvm; do
    dump="$work/closure_generic.$stage"
    "$JIANGC" "--dump-$stage" -o "$dump" test/rebuild/run/closure_generic_capture.jiang
    test "$(grep -Ec '^(core[.]func|llvm)[.]func[(][)].*@builtin[.]FnOnce::.*::@deinit' "$dump")" -eq 2
    if grep -Fq '!core.generic.type<' "$dump"; then exit 1; fi
done

# 相同长度复用方法，两个不同长度生成两个实例。公共 IR 不保留未绑定长度或常量读取。
"$JIANGC" --dump-core -o "$work/pattern.core" test/rebuild/run/pattern_length.jiang
test "$(grep -c '^core.func.func(.*::@instance.*::@size' "$work/pattern.core")" -eq 2
test "$(grep -c 'core.func.call(.*::@instance.*::@size' "$work/pattern.core")" -eq 3
if grep -Eq '@unused|jiang.sema.(array|param|const_read|const_param)|core[.]generic[.]' \
    "$work/pattern.core"; then exit 1; fi

# 模板中记录接收者类型和需求。实际方法表按实现共享，调用方只读取所选槽。
src_trait=test/lang/generic/run/generic_trait_object_vtable.jiang
"$JIANGC" --function read --dump-sema -o "$work/template.sema" "$src_trait"
grep -Fq 'jiang.sema.method_table() #jiang.sema.implementation<' "$work/template.sema"
"$JIANGC" --dump-core -o "$work/template.core" "$src_trait"
if grep -Fq 'jiang.sema.method_table(' "$work/template.core"; then exit 1; fi
# 共享视图、扩展实现和带析构的拥有者只推导一次，两个接收者各自绑定一个只读表。
for kind in view owner; do
    src="test/rebuild/run/specialization_vtable_$kind.jiang"
    "$JIANGC" --dump-resolution -o "$work/vtable-$kind.calls" "$src"
    test "$(grep -c 'jiang[.]sema[.]inferred_call().*@marker' "$work/vtable-$kind.calls")" -eq 1
    "$JIANGC" --dump-core -o "$work/vtable-$kind.core" "$src"
    if grep -Fq 'jiang.sema.method_table(' "$work/vtable-$kind.core"; then exit 1; fi
    "$JIANGC" --emit-llvm -o "$work/vtable-$kind.ll" "$src"
    test "$(grep -Fc 'internal constant { i64, ptr, ptr }' "$work/vtable-$kind.ll")" -eq 2
done
src_view=test/rebuild/run/dynamic_view_dispatch.jiang
for stage in sema core llvm; do
    "$JIANGC" --dump-"$stage" -o "$work/view.$stage" "$src_view"
    test "$(grep -Fc '.call_indirect(' "$work/view.$stage")" -eq 2
done
grep -Fq 'jiang.ownership.retype(' "$work/view.sema"
grep -Fq 'core.mem.retype(' "$work/view.core"
grep -Fq 'llvm.retype(' "$work/view.llvm"
"$JIANGC" --emit-llvm -o "$work/view.ll" "$src_view"
test "$(grep -Fc 'internal constant { i64, ptr, ptr, ptr }' "$work/view.ll")" -eq 2
grep -Eq 'call i64 %v[0-9]+[(]\{ ptr, i64 \}' "$work/view.ll"
"$JIANGC" --emit-llvm -o "$work/reuse.ll" test/rebuild/run/dynamic_view_reuse.jiang
test "$(grep -Fc 'internal constant { i64, ptr, ptr }' "$work/reuse.ll")" -eq 1

# 同一种实现只生成一张表。表尾的析构函数消费拥有者，先执行具体清理再释放堆存储。
"$JIANGC" --emit-llvm -o "$work/owner-reuse.ll" test/rebuild/run/dynamic_owner_reuse.jiang
test "$(grep -Fc 'internal constant { i64, ptr, ptr }' "$work/owner-reuse.ll")" -eq 1
src_owner=test/lang/constant/run/global_const_trait_owned.jiang
for stage in sema core llvm; do
    "$JIANGC" --dump-"$stage" -o "$work/owner.$stage" "$src_owner"
    grep -Fq '!core.mem.box<!core.mem.opaque<@Value>> =' "$work/owner.$stage"
    test "$(grep -Fc '.call_indirect(' "$work/owner.$stage")" -eq 3
    test "$(grep -Fc '.heap_free(' "$work/owner.$stage")" -eq 1
done
grep -Fq 'jiang.ownership.drop(' "$work/owner.sema"
grep -Fq 'core.func.call_indirect(' "$work/owner.core"
grep -Fq 'llvm.call_indirect(' "$work/owner.llvm"
"$JIANGC" --emit-llvm -o "$work/owner.ll" "$src_owner"
grep -Eq 'call void %v[0-9]+[(]ptr %v[0-9]+[)]' "$work/owner.ll"
test "$(grep -Fc 'call void @free(' "$work/owner.ll")" -eq 1

# 返回来源从第二个显式实参取得。各层保留契约，发射时仍只传接收者与两个引用。
src_return=test/rebuild/run/dynamic_return_method.jiang
flow='#core.func.contract<#jiang.sema.life<#jiang.sema.flow<#jiang.sema.param<2, 0>, #jiang.sema.result<0>>>'
for stage in sema core llvm; do
    "$JIANGC" --function run --dump-"$stage" -o "$work/returns.$stage" "$src_return"
    grep -Fq "$flow" "$work/returns.$stage"
    grep -Fq '.call_indirect(' "$work/returns.$stage"
done
"$JIANGC" --emit-llvm -o "$work/returns.ll" "$src_return"
grep -Eq 'call ptr %v[0-9]+[(]\{ ptr, i64 \} %v[0-9]+, ptr %v[0-9]+, ptr %v[0-9]+[)]' "$work/returns.ll"

# 普通函数指针直接按形参编号传播借用，函数值和契约都不占用被调函数的实参位置。
src_callback=test/rebuild/run/named_callback_apply.jiang
callback_flow='#core.func.contract<#jiang.sema.life<#jiang.sema.flow<#jiang.sema.param<1, 0>, #jiang.sema.result<0>>>'
for stage in sema core llvm; do
    "$JIANGC" --function apply --dump-"$stage" -o "$work/callback.$stage" "$src_callback"
    grep -Fq "$callback_flow" "$work/callback.$stage"
    grep -Fq '.call_indirect(' "$work/callback.$stage"
done
"$JIANGC" --emit-llvm -o "$work/callback.ll" "$src_callback"
grep -Eq 'call ptr %v[0-9]+[(]ptr %v[0-9]+, ptr %v[0-9]+[)]' "$work/callback.ll"

# 回调写回经各方言转换保留在指针上。经过高阶转发，运行时仍只传目标地址和切片。
src_write=test/rebuild/run/pointer_write_explicit.jiang
write='#jiang.sema.life<#jiang.sema.flow<#jiang.sema.param<1, 0>, #jiang.sema.param<0, 1>>>'
for stage in sema core llvm; do
    "$JIANGC" --function exercise --dump-"$stage" -o "$work/write.$stage" "$src_write"
    grep -Fq "$write" "$work/write.$stage"
    grep -Fq '.call_indirect(' "$work/write.$stage"
done
"$JIANGC" --emit-llvm -o "$work/write.ll" test/rebuild/run/pointer_write_forward.jiang
grep -Eq 'call void %v[0-9]+[(]ptr %v[0-9]+, \{ ptr, i64 \} %v[0-9]+[)]' "$work/write.ll"

# 编译期选择的回调只留下整数。运行时选择在三个方言中均保持 SSA 间接调用。
src_fn=test/rebuild/run/raw_fn_eval.jiang
"$JIANGC" --dump-sema -o "$work/fn.sema" "$src_fn"
"$JIANGC" --dump-core -o "$work/fn.core" "$src_fn"
"$JIANGC" --dump-llvm -o "$work/fn.llvm" "$src_fn"
"$JIANGC" --emit-llvm -o "$work/fn.ll" "$src_fn"
for stage in sema core llvm; do
    case "$stage" in
        sema) dialect=jiang.sema ;;
        core) dialect=core.func ;;
        llvm) dialect=llvm ;;
    esac
    test "$(grep -Fc "$dialect.address()" "$work/fn.$stage")" -eq 2
    test "$(grep -Fc "$dialect.call_indirect(" "$work/fn.$stage")" -eq 1
done
grep -Eq 'call i64 %v[0-9]+\(i64 ' "$work/fn.ll"

# 函数签名与推导的指针类型同时保留调用效果。导出的调用只传一个整数参数。
src_effect=test/rebuild/run/fn_effect_eval.jiang
for stage in sema core llvm comptime; do
    "$JIANGC" --dump-"$stage" -o "$work/effect.$stage" "$src_effect"
    grep -Eq '#core.func.signature<@inc, .*#core.func.unsafe>' "$work/effect.$stage"
    grep -Eq '!core.func.pointer<.*#core.func.unsafe> = .*address[(][)]' "$work/effect.$stage"
    grep -Eq 'call_indirect[(]%[0-9]+, %[0-9]+[)]' "$work/effect.$stage"
done
"$JIANGC" --emit-llvm -o "$work/effect.ll" "$src_effect"
grep -Eq 'call i64 @[.]jiang[.]f[0-9]+[(]i64 %v[0-9]+[)]' "$work/effect.ll"
if grep -Fq 'core.func.unsafe' "$work/effect.ll"; then exit 1; fi

# 两个源码声明共享一个外部链接名，直接调用和函数取址都保留调用效果。
# 显式接收者按声明类型检查。通过只读引用写字段必须失败。
cat >"$work/receiver.jiang" <<'JIANG'
struct A {
    Int n!;
    Int get(A& self) { self.n }
    Void set(A&! self, Int n) { self.n = n; }
    Int take(A self) { self.n }
}
Int main() {
    A a! = A(n = 40);
    a.set(42);
    assert(a.get() == 42);
    a.take()
}
JIANG
"$JIANGC" --check "$work/receiver.jiang"
sed 's/set(A&!/set(A\&/' "$work/receiver.jiang" >"$work/readonly.jiang"
if "$JIANGC" --check "$work/readonly.jiang" 2>"$work/readonly.err"; then exit 1; fi
grep -Fxq immutable_assignment_target "$work/readonly.err"

src_extern=test/rebuild/run/extern_shared.jiang
# 单条声明与声明块中的函数均在请求上发布自己的签名，即使链接名相同。
"$JIANGC" --dump-resolution "$src_extern" >"$work/extern.resolution"
for name in labs second; do
    grep -Eq "sema[.]declared.*#core[.]func[.]signature<@${name}," "$work/extern.resolution"
done
for stage in sema core llvm; do
    "$JIANGC" --dump-"$stage" -o "$work/extern.$stage" "$src_extern"
    test "$(grep -Ec '^[a-z.]+[.]func[(][)] .*#core.func.unsafe, @.abi::@labs>' "$work/extern.$stage")" -eq 2
    grep -Fq '.address() #core.func.signature<@second,' "$work/extern.$stage"
    grep -Fq '.call_indirect(' "$work/extern.$stage"
done
"$JIANGC" --emit-llvm -o "$work/extern.ll" "$src_extern"
test "$(grep -Fxc 'declare i64 @"labs"(i64)' "$work/extern.ll")" -eq 1
test "$(grep -Fc 'call i64 @"labs"(' "$work/extern.ll")" -eq 2
"$JIANGC" --emit-llvm -o "$work/ffi-heap.ll" test/rebuild/run/extern_heap.jiang
test "$(grep -Ec '^declare .*@(malloc|free|"malloc"|"free")[(]' "$work/ffi-heap.ll")" -eq 2

# 同一外部地址的别名跨方言保持唯一。可写权限由 Jiang 约束，宿主仍可修改只读绑定指向的变量。
src_data=test/rebuild/run/foreign_global_paths.jiang
for stage in sema core llvm; do
    "$JIANGC" --dump-"$stage" -o "$work/data.$stage" "$src_data"
    test "$(grep -Ec '^[a-z.]+[.]global[(][)] .*@.abi::@ffi_count>' "$work/data.$stage")" -eq 1
    grep -Eq '[.]address_of[(][)] .*@.abi::@ffi_count>' "$work/data.$stage"
done
"$JIANGC" --emit-llvm -o "$work/data.ll" "$src_data"
test "$(grep -Fxc '@"ffi_count" = external global i64' "$work/data.ll")" -eq 1
"$JIANGC" --emit-llvm -o "$work/status.ll" test/rebuild/run/foreign_global_storage.jiang
grep -Fxq '@"status" = external global i64' "$work/status.ll"
"$LLVM_CLANG" -ffreestanding -c test/rebuild/run/foreign_global_paths.c -o "$work/host data.o"
"$JIANGC" --linker "$LLVM_CLANG" --link-arg "$work/host data.o" -o "$work/data" "$src_data"
code=0
"$work/data" || code=$?
test "$code" = 42

# 默认实参反复取址时，匿名函数在各阶段只生成一份。常量求值也从语义方言开始。
for stage in sema core; do
    "$JIANGC" --dump-"$stage" -o "$work/environment.$stage" test/rebuild/run/closure_environment.jiang
    test "$(grep -Fc 'func() #core.func.signature<@lambda.' "$work/environment.$stage")" -eq 2
    test "$(grep -Fc '.call_indirect(' "$work/environment.$stage")" -eq 2
    grep -Fq '!core.aggregate.tuple<!jiang.ownership.shared<' "$work/environment.$stage"
done
"$JIANGC" --dump-sema -o "$work/forward.sema" test/rebuild/run/closure_forward.jiang
for caller in forward apply; do
    test "$(grep -Fc "func() #core.func.signature<@$caller," "$work/forward.sema")" -eq 1
done
if grep -Fq '::@callback.' "$work/forward.sema"; then exit 1; fi
for stage in sema core; do
    "$JIANGC" --dump-"$stage" -o "$work/abi.$stage" test/rebuild/run/closure_abi.jiang
    test "$(grep -Fc 'func() #core.func.signature<@recurse,' "$work/abi.$stage")" -eq 1
    test "$(grep -Fc 'global() #core.mem.binding<@closure.table.' "$work/abi.$stage")" -eq 3
    grep -Fq '!core.mem.opaque<@builtin.Fn,' "$work/abi.$stage"
    grep -Fq '.call_indirect(' "$work/abi.$stage"
done
src_lambda=test/rebuild/run/lambda_eval.jiang
for stage in sema core llvm comptime; do
    "$JIANGC" --dump-"$stage" -o "$work/lambda.$stage" "$src_lambda"
    case "$stage" in
        sema) dialect=jiang.sema ;;
        core|comptime) dialect=core.func ;;
        llvm) dialect=llvm ;;
    esac
    test "$(grep -Fc "$dialect.func() #core.func.signature<@lambda." "$work/lambda.$stage")" -eq 1
    test "$(grep -Fc "$dialect.call_indirect(" "$work/lambda.$stage")" -eq 1
done
grep -Fq 'jiang.sema.func() #core.func.signature<@lambda.' "$work/lambda.comptime"
test "$(grep -Fc 'core.func.address() #core.func.signature<@lambda.' "$work/lambda.core")" -eq 2
if "$JIANGC" --function main --check test/rebuild/fail/lambda_borrow.jiang 2>"$work/lambda.err"; then exit 1; fi
grep -qx mutable_borrow_conflict "$work/lambda.err"

# 函数局部类型别名在语义阶段解析，显式和推导调用复用相同的实例。
"$JIANGC" --dump-core -o "$work/alias.core" test/rebuild/run/type_alias_chain.jiang
test "$(grep -c '^core.func.func(.*@echo::@instance' "$work/alias.core")" -eq 2
test "$(grep -c 'core.func.call(.*@echo::@instance' "$work/alias.core")" -eq 3
if grep -Eq 'jiang.sema[.]|@Input|@Output' "$work/alias.core"; then exit 1; fi

# 部分标注、实例别名和具名构造器共用同一实例。推导不改写实参，也不向公共方言传递空位。
"$JIANGC" --dump-core -o "$work/init.core" test/rebuild/run/init_infer_module.jiang
test "$(grep -c '^core.func.func(.*@Slot::@instance.*::@make' "$work/init.core")" -eq 1
test "$(grep -c 'core.func.call(.*@Slot::@instance.*::@make' "$work/init.core")" -eq 3
"$JIANGC" --dump-core -o "$work/infer.core" test/rebuild/run/init_infer_eval.jiang
test "$(grep -c 'core.func.call(.*@Box::@instance.*::@make' "$work/infer.core")" -eq 1
if grep -Eq 'jiang.sema[.](nominal_pattern|any_type|any_const|param)|core[.]generic[.]' \
    "$work/init.core" "$work/infer.core"; then
    exit 1
fi

# 两个重载各自实例化。静态切片按内容共享一个实例，约束模式不进入公共 IR。
"$JIANGC" --dump-core -o "$work/shape.core" test/rebuild/run/where_shape_overload.jiang
test "$(grep -c '^core.func.func(.*@read.*::@instance' "$work/shape.core")" -eq 2
"$JIANGC" --dump-core -o "$work/suffix.core" test/rebuild/run/where_shape_suffix.jiang
test "$(grep -c '^core.func.func(.*@result::@instance' "$work/suffix.core")" -eq 1
test "$(grep -c 'core.func.call(.*@result::@instance' "$work/suffix.core")" -eq 2
if grep -Fq 'jiang.sema.' "$work/shape.core" "$work/suffix.core"; then exit 1; fi

# 落选模板不生成实例。隐式与显式绑定共享同一个二元重载实例。
src=test/rebuild/run/overload_demand.jiang
"$JIANGC" --dump-core -o "$work/overload.core" "$src"
test "$(grep -c '^core.func.func(.*::@instance' "$work/overload.core")" -eq 1
test "$(grep -c 'core.func.call(.*@add[.].*::@instance' "$work/overload.core")" -eq 2
if grep -Fq '@score::@instance' "$work/overload.core"; then exit 1; fi
if "$JIANGC" --function score --check "$src" 2>"$work/overload.err"; then exit 1; fi
grep -Fxq 'ambiguous_call_overload' "$work/overload.err"
"$JIANGC" --function dep.read --dump-sema -o "$work/overload.sema" test/rebuild/run/overload_module.jiang
grep -Fq '@read.1' "$work/overload.sema"

# 每个接收者和方法实参组合只生成一个实例。未调用的方法只在源级检查。
src=test/rebuild/run/generic_method_demand.jiang
"$JIANGC" --function Number.add --dump-sema -o "$work/generic_method.sema" "$src"
grep -Fq '@Number::@add::@M' "$work/generic_method.sema"
grep -Fq '@Number::@N' "$work/generic_method.sema"
"$JIANGC" --dump-core -o "$work/generic_method.core" "$src"
test "$(grep -c '^core.func.func(.*@Number::@instance.*::@add::@instance' "$work/generic_method.core")" -eq 4
test "$(grep -c 'core.func.call(.*@Number::@instance.*::@add::@instance' "$work/generic_method.core")" -eq 5
if grep -Eq '@unused|jiang.sema.(const_read|const_param)' "$work/generic_method.core"; then exit 1; fi

# 约束决定模板中的移动语义，绑定可复制的整数不能改写为隐式复制。
src=test/rebuild/run/where_recursive.jiang
"$JIANGC" --dump-sema -o "$work/recursive.sema" "$src"
test "$(grep -c 'core.generic.layout(' "$work/recursive.sema")" -eq 1
test "$(grep -c '!core.arith.ui<8> = jiang.ownership.move(' "$work/recursive.sema")" -eq 2
"$JIANGC" --dump-core -o "$work/recursive.core" "$src"
test "$(grep -c '^core.func.func(' "$work/recursive.core")" -eq 5
if grep -Eq 'jiang.sema.(layout|param)|core[.]generic[.]' "$work/recursive.core"; then exit 1; fi
"$JIANGC" --dump-core -o "$work/nested.core" test/rebuild/run/where_nested_layout.jiang
test "$(grep -c '^core.func.func(.*@size::@instance' "$work/nested.core")" -eq 4
if grep -Eq 'jiang.sema.(layout|param)|core[.]generic[.]' "$work/nested.core"; then exit 1; fi

# 临时求值区域同时展示语言操作和公共操作。普通输出只保留已物化的结果。
src=test/rebuild/run/comptime_pass_call.jiang
"$JIANGC" --dump-comptime -o "$work/request.ir" "$src"
grep -Fxq 'jiang.sema.comptime() {' "$work/request.ir"
grep -Fxq 'core.func.initializer() {' "$work/request.ir"
grep -F 'jiang.sema.call(' "$work/request.ir" | grep -Fq 'signature<@add,'
grep -F 'core.func.call(' "$work/request.ir" | grep -Fq 'signature<@add,'
grep -Fq 'jiang.sema.add(' "$work/request.ir"
grep -Fq 'core.arith.addi(' "$work/request.ir"
"$JIANGC" --function main --dump-core -o "$work/folded.core" "$src"
grep -Fq 'bits(42)' "$work/folded.core"
if grep -Eq 'jiang.sema.comptime|core.func.(call|initializer)' "$work/folded.core"; then exit 1; fi
"$JIANGC" --dump-comptime -o "$work/demand.ir" test/rebuild/run/comptime_pass_demand.jiang
grep -Fq 'core.func.func() #core.func.signature<@next,' "$work/demand.ir"
if grep -Fq 'core.func.func() #core.func.signature<@unused,' "$work/demand.ir"; then exit 1; fi
# 模板保留求值区域。只查询声明不执行断言，实例绑定后必须执行未使用的局部常量。
src=test/rebuild/run/comptime_template_chain.jiang
"$JIANGC" --function calculate --dump-sema -o "$work/deferred.sema" "$src"
test "$(grep -c 'jiang.sema.comptime_read(' "$work/deferred.sema")" -eq 3
test "$(grep -c '^jiang.sema.comptime(' "$work/deferred.sema")" -eq 3
grep -Fq 'jiang.sema.const_read(' "$work/deferred.sema"
"$JIANGC" --dump-comptime -o "$work/deferred.ir" "$src"
test "$(grep -c '^core.func.initializer(' "$work/deferred.ir")" -eq 6
"$JIANGC" --dump-core -o "$work/deferred.core" "$src"
grep -Fq 'bits(42)' "$work/deferred.core"
if grep -Eq 'jiang.sema.|core.func.call.*@inc,' "$work/deferred.core"; then exit 1; fi
src=test/rebuild/fail/comptime_template_assert.jiang
"$JIANGC" --function positive --check "$src"
if "$JIANGC" --dump-comptime -o "$work/partial.ir" "$src" 2>"$work/deferred.err"; then exit 1; fi
test ! -e "$work/partial.ir"
grep -Fxq comptime_assertion_failed "$work/deferred.err"
grep -Fq 'comptime_template_assert.jiang:6:36' "$work/deferred.err"

# 聚合值的字段在原读取点展开，泛型调用与后续求值区域共享局部常量的实参。
src=test/rebuild/run/comptime_template_product.jiang
"$JIANGC" --function calculate --dump-sema -o "$work/product-template.sema" "$src"
test "$(grep -c 'jiang.sema.comptime_read(' "$work/product-template.sema")" -eq 3
"$JIANGC" --dump-core -o "$work/product-template.core" "$src"
test "$(grep -c '^core.func.func(.*@calculate::@instance' "$work/product-template.core")" -eq 2
test "$(grep -c '^core.func.func(.*@sum::@instance' "$work/product-template.core")" -eq 2
grep -F 'record<@Box,' "$work/product-template.core" | grep -Fq 'core.aggregate.pack('
if grep -Eq 'jiang.sema.(comptime|const_read)|#core.aggregate.product' "$work/product-template.core"; then exit 1; fi
"$JIANGC" --function calculate --dump-sema -o "$work/inferred.sema" test/lang/constant/run/local_const_generic.jiang
test "$(grep -c 'jiang.sema.comptime_read(' "$work/inferred.sema")" -eq 2

# 空载荷、嵌套可选值与带显式判别值的枚举在模板内保留请求，在实例内仅构造活动成员。
for kind in variant optional tag; do
    src=test/rebuild/run/comptime_template_$kind.jiang
    case "$kind" in
        variant) target=calculate; count=5 ;;
        optional) target=choose; count=4 ;;
        tag) target=choose; count=5 ;;
    esac
    "$JIANGC" --function "$target" --dump-sema -o "$work/$kind-template.sema" "$src"
    test "$(grep -c 'jiang.sema.comptime_read(' "$work/$kind-template.sema")" -eq "$count"
    "$JIANGC" --dump-core -o "$work/$kind-template.core" "$src"
    grep -Fq 'core.aggregate.inject(' "$work/$kind-template.core"
    if [ "$kind" = tag ]; then grep -Fq 'core.aggregate.tag(' "$work/$kind-template.core"; fi
    if grep -Eq 'jiang.sema.(comptime|const_read)|#core.aggregate.variant' "$work/$kind-template.core"; then exit 1; fi
done

# 两个实例分别求值一次。默认参数中的局部常量与显式块是两个独立的请求。
for kind in env inferred field frame; do
  "$JIANGC" --dump-comptime -o "$work/$kind.ir" "test/rebuild/run/comptime_cache_$kind.jiang"
  case "$kind" in
    env|inferred) count=4 ;;
    field) count=2 ;;
    frame) count=1 ;;
  esac
  test "$(grep -c '^jiang[.]sema[.]comptime(' "$work/$kind.ir")" -eq "$count"
  test "$(grep -c '^core[.]func[.]initializer(' "$work/$kind.ir")" -eq "$count"
done
if "$JIANGC" --dump-comptime -o "$work/failed.ir" test/rebuild/fail/comptime_pass_limit.jiang 2>"$work/depth.err"; then
  exit 1
fi
test ! -e "$work/failed.ir"
grep -qx comptime_recursion_limit "$work/depth.err"

# 常量槽在模板中保留声明符号。相同值的编译期调用与运行期调用只发射一份函数。
src=test/lang/generic/run/const_generic_forwarding.jiang
"$JIANGC" --function leaf --dump-sema -o "$work/leaf.sema" "$src"
grep -Fq 'jiang.sema.const_read()' "$work/leaf.sema"
grep -Fq '@leaf::@N' "$work/leaf.sema"
"$JIANGC" --dump-core -o "$work/leaf.core" "$src"
test "$(grep -c '^core.func.func(.*@leaf::@instance' "$work/leaf.core")" -eq 3
test "$(grep -c '^core.func.func(' "$work/leaf.core")" -eq 10
if grep -Eq 'jiang.sema.(const_read|const_param)' "$work/leaf.core"; then exit 1; fi

# 同名形参在语义 IR 中保留不同的符号。按相同类型和值复用实例，公共 IR 仅包含具体类型。
src=test/rebuild/run/generic_domain_order.jiang
"$JIANGC" --dump-sema -o "$work/domain.sema" "$src"
for method in first last; do
  grep -Fq "#jiang.sema.const_param<!core.generic.type<@$method::@T>, @$method::@T.const>" "$work/domain.sema"
done
"$JIANGC" --dump-core -o "$work/domain.core" "$src"
test "$(grep -c '^core.func.func(.*@first::@instance' "$work/domain.core")" -eq 2
test "$(grep -c '^core.func.func(.*@last::@instance' "$work/domain.core")" -eq 2
if grep -Eq 'jiang.sema|::@T' "$work/domain.core"; then exit 1; fi

# 相等的结构体按值复用实例。转发模板与叶函数各保留两个不同实参。
src=test/rebuild/run/const_product_identity.jiang
"$JIANGC" --function sum --dump-sema -o "$work/product.sema" "$src"
grep -Fq 'jiang.sema.const_read()' "$work/product.sema"
grep -Fq '@sum::@P' "$work/product.sema"
"$JIANGC" --dump-core -o "$work/product.core" "$src"
test "$(grep -c '^core.func.func(.*@relay::@instance' "$work/product.core")" -eq 2
test "$(grep -c '^core.func.func(.*@sum::@instance' "$work/product.core")" -eq 2
if grep -Eq 'jiang.sema.(const_read|const_param|product)' "$work/product.core"; then exit 1; fi

# 形参类型中的数组只在模板中保留长度和元素符号，转发到具体实例时恢复逻辑长度。
src=test/rebuild/run/const_shape_relay.jiang
"$JIANGC" --function first --dump-sema -o "$work/shape.sema" "$src"
grep -Fq '!jiang.sema.array<!core.generic.type<@first::@T>' "$work/shape.sema"
grep -Fq '@first::@N' "$work/shape.sema"
grep -Fq '@first::@P' "$work/shape.sema"
grep -Fq 'jiang.place.index(' "$work/shape.sema"
"$JIANGC" --dump-core -o "$work/shape.core" "$src"
grep -Eq '!core.aggregate.array<!core.arith.sindex<[0-9]+>, 2> = core.aggregate.pack' "$work/shape.core"
if grep -Eq 'jiang.sema.(array|const_read|const_param|param)|core[.]generic[.]' "$work/shape.core"; then exit 1; fi
"$JIANGC" --dump-core -o "$work/shape_keys.core" test/rebuild/run/const_shape_identity.jiang
test "$(grep -c '^core.func.func(.*@score::@instance' "$work/shape_keys.core")" -eq 3

src=test/rebuild/run/sentinel_product_global.jiang
"$JIANGC" --dump-core -o "$work/product_tail.core" "$src"
grep -Fq '#core.aggregate.product<!core.aggregate.record<@Point,' "$work/product_tail.core"
grep -Fq 'bits(17), bits(25)' "$work/product_tail.core"
if grep -Fq 'jiang.sema' "$work/product_tail.core"; then exit 1; fi
"$JIANGC" --emit-llvm -o "$work/product_tail.ll" "$src"
grep -F 'constant [2 x { i64, i64 }]' "$work/product_tail.ll" | grep -Fq '{ i64 17, i64 25 } ]'

src=test/rebuild/run/sentinel_variant_global.jiang
"$JIANGC" --dump-core -o "$work/variant_tail.core" "$src"
grep -Fq '#core.aggregate.variant<!core.aggregate.sum<' "$work/variant_tail.core"
grep -Fq 'bits(117), 2, #core.aggregate.product<!core.aggregate.record<@E::@c,' "$work/variant_tail.core"
if grep -Fq 'jiang.sema' "$work/variant_tail.core"; then exit 1; fi
"$JIANGC" --emit-llvm -o "$work/variant_tail.ll" "$src"
grep -Fq '{ i8 117, [2 x i64] [i64 17, i64 25] }' "$work/variant_tail.ll"
"$JIANGC" --dump-core -o "$work/variant_keys.core" test/rebuild/run/sentinel_variant_identity.jiang
test "$(grep -c '^core.func.func(.*@read::@instance' "$work/variant_keys.core")" -eq 3
"$JIANGC" --dump-core -o "$work/null_keys.core" test/rebuild/run/sentinel_variant_null.jiang
test "$(grep -c '^core.func.func(.*@read::@instance' "$work/null_keys.core")" -eq 2

src=test/lang/generic/run/const_generic_array_param_identity.jiang
"$JIANGC" --function first --dump-sema -o "$work/array_param.sema" "$src"
grep -Fq '!jiang.sema.array<' "$work/array_param.sema"
grep -Fq 'jiang.place.index(' "$work/array_param.sema"
"$JIANGC" --dump-core -o "$work/array_param.core" "$src"
grep -Fq '!core.aggregate.array<' "$work/array_param.core"
if grep -Eq 'jiang.sema.(array|const_param)' "$work/array_param.core"; then exit 1; fi

src=test/rebuild/run/slice_self_generic_mut.jiang
"$JIANGC" --dump-sema -o "$work/slice_self.sema" "$src"
grep -Fq '!core.mem.slice<!core.generic.type<@extend.0::@T>, 1, @extend.0::@S>' "$work/slice_self.sema"
grep -Fq '!core.mem.slice<!core.generic.type<@extend.0::@T>, 0, @extend.0::@S>' "$work/slice_self.sema"
"$JIANGC" --dump-core -o "$work/slice_self.core" "$src"
test "$(grep -Fc 'sindex<64>, 1, bits(7)> = core.mem.borrow_slice(' "$work/slice_self.core")" -eq 1
test "$(grep -Ec 'core[.]func[.]call.*::@put, .*sindex<64>, 1, bits[(]7[)]>' "$work/slice_self.core")" -eq 2
test "$(grep -Fc 'sindex<64>, 0, bits(7)> = core.mem.reborrow_slice(' "$work/slice_self.core")" -eq 1
if grep -Fq 'jiang.sema' "$work/slice_self.core"; then exit 1; fi
"$JIANGC" --dump-core -o "$work/slice_owner.core" test/rebuild/run/slice_self_owner.jiang
grep -Fq '!core.mem.owned_slice<!core.arith.sindex<64>, 1, bits(42)>' "$work/slice_owner.core"

"$JIANGC" --emit-llvm -o "$work/slice_fn.ll" test/rebuild/run/slice_self_erased.jiang
grep -Fq 'insertvalue { ptr, i64 }' "$work/slice_fn.ll"
grep -Eq 'call i64 .*[(][{] ptr, i64 [}] ' "$work/slice_fn.ll"

src=test/rebuild/run/slice_param_forward.jiang
"$JIANGC" --function run --dump-sema -o "$work/slice_param.sema" "$src"
grep -Fq '!core.mem.slice<!core.arith.sindex<64>, 0, @run::@S>' "$work/slice_param.sema"
grep -Fq 'jiang.ownership.borrow_slice(' "$work/slice_param.sema"
"$JIANGC" --dump-core -o "$work/slice_param.core" "$src"
grep -Fq '!core.mem.slice<!core.arith.sindex<64>, 0, bits(42)>' "$work/slice_param.core"
if grep -Eq 'jiang.sema.(array|const_param)|@run::@S' "$work/slice_param.core"; then exit 1; fi

# 枚举形参先读取底层整数，再恢复名义标签。具名常量和限定成员共享同一绑定。
src=test/rebuild/run/enum_arg_identity.jiang
"$JIANGC" --function score --dump-sema -o "$work/enum_arg.sema" "$src"
grep -F 'jiang.sema.const_read()' "$work/enum_arg.sema" | grep -Fq '!core.aggregate.tag<@Kind, !core.arith.si<8>>'
"$JIANGC" --dump-core -o "$work/enum_arg.core" "$src"
test "$(grep -c '^core.func.func(.*@score::@instance' "$work/enum_arg.core")" -eq 1
grep -Fq 'core.aggregate.tag(' "$work/enum_arg.core"
if grep -Eq 'jiang.sema.(const_read|const_param)' "$work/enum_arg.core"; then exit 1; fi

# 模板保留成员的符号读取。具体绑定后，构造和匹配使用相同的判别值。
src=test/rebuild/run/generic_sum_deferred.jiang
"$JIANGC" --function read --dump-sema -o "$work/sum.sema" "$src"
test "$(grep -c 'jiang.sema.const_read().*@Level::@instance.*::@next' "$work/sum.sema")" -eq 2
"$JIANGC" --dump-core -o "$work/sum.core" "$src"
test "$(grep -c '^core.func.func(.*@read::@instance' "$work/sum.core")" -eq 2
test "$(grep -c 'core.aggregate.inject(' "$work/sum.core")" -eq 2
for n in 11 21; do
    test "$(grep -Fc "bits($n)" "$work/sum.core")" -eq 2
done
if grep -Eq 'jiang.sema.(const_read|const_param|layout)|core[.]generic[.]' "$work/sum.core"; then exit 1; fi

# 常量不同的结构体保留不同的成员。编译期与运行期使用同一绑定时只产生一个定义。
"$JIANGC" --dump-core -o "$work/records.core" test/rebuild/run/nominal_method.jiang
test "$(grep -c '^core.func.func(.*@Wrap::@instance.*::@sum' "$work/records.core")" -eq 2
"$JIANGC" --dump-core -o "$work/comptime_method.core" test/rebuild/run/nominal_comptime.jiang
test "$(grep -c '^core.func.func(.*@Add::@instance.*::@result' "$work/comptime_method.core")" -eq 1
if grep -Eq 'jiang.sema.(param|const_read|const_param)|core[.]generic[.]' \
    "$work/records.core" "$work/comptime_method.core"; then
  exit 1
fi

# 使用标准库源码验证连续推进、元素内部的借用和隐式协议调用。
cp src/std/collection/iterator.jiang "$work/iterator.jiang"
cp test/rebuild/fixtures/iteration_std.jiang "$work/iteration.jiang"
"$JIANGC" --dump-core -o "$work/iteration.core" "$work/iteration.jiang"
test "$(grep -c 'core.func.call(.*::@make_iterator,' "$work/iteration.core")" -eq 1
test "$(grep -c 'core.func.call(.*::@next,' "$work/iteration.core")" -eq 5
"$JIANGC" --linker "$LLVM_CLANG" -o "$work/iteration" "$work/iteration.jiang"
code=0
"$work/iteration" || code=$?
test "$code" = 42

src=test/rebuild/run/calls.jiang
for stage in signatures sema core llvm; do
  "$JIANGC" "--dump-$stage" -o "$work/$stage.txt" "$src"
done
grep -q 'core.func.signature<@main,' "$work/signatures.txt"
grep -q 'jiang.sema.call(' "$work/sema.txt"
grep -q 'core.arith.addi(' "$work/core.txt"
grep -q 'core.func.call(' "$work/core.txt"
grep -q 'llvm.call(' "$work/llvm.txt"
grep -q 'llvm.return(' "$work/llvm.txt"
if grep -q 'jiang.sema[.]' "$work/core.txt" "$work/llvm.txt"; then
  echo "unexpected source operation after conversion" >&2
  exit 1
fi

src=test/rebuild/run/scalars.jiang
"$JIANGC" --dump-core -o "$work/cfg.txt" "$src"
"$JIANGC" --dump-llvm -o "$work/branches.txt" "$src"
"$JIANGC" --emit-llvm -o "$work/scalars.ll" "$src"
grep -q 'core.cf.cond_br(' "$work/cfg.txt"
grep -q 'llvm.cond_br(' "$work/branches.txt"
grep -q 'icmp ult i64' "$work/scalars.ll"
grep -q 'icmp slt i8' "$work/scalars.ll"
grep -q 'phi i1 ' "$work/scalars.ll"
grep -q 'phi i8 ' "$work/scalars.ll"
grep -q 'zext i8 ' "$work/scalars.ll"

"$JIANGC" --dump-sema -o "$work/heap.sema" test/rebuild/run/closure_heap.jiang
test "$(grep -Fc 'func() #core.func.signature<@builtin.Fn::@owner.' "$work/heap.sema")" -eq 1
grep -Fq 'jiang.ownership.heap_free' "$work/heap.sema"
"$JIANGC" --emit-llvm -o "$work/stack.ll" test/rebuild/run/closure_abi.jiang
if grep -Eq '@(malloc|free)\(' "$work/stack.ll"; then exit 1; fi

"$JIANGC" --dump-sema -o "$work/contract.sema" test/rebuild/run/closure_contract.jiang
test "$(grep -Ec 'func\(\) #core.func.signature<@lambda.*#jiang.sema.param<2, 0>' "$work/contract.sema")" -eq 3
"$JIANGC" --dump-sema -o "$work/write.sema" test/rebuild/run/closure_contract_write.jiang
grep -Fq '#jiang.sema.flow<#jiang.sema.param<2, 0>, #jiang.sema.param<1, 1>>' "$work/write.sema"

src=test/rebuild/run/callable_owner.jiang
"$JIANGC" --dump-sema -o "$work/callable.ir" "$src"
grep -q '@builtin.FnOnce.*jiang.ownership.move(' "$work/callable.ir"
grep -q 'jiang.ownership.heap_free(' "$work/callable.ir"
grep -q 'jiang.sema.call_indirect(' "$work/callable.ir"

src=test/rebuild/run/inline_callback.jiang
"$JIANGC" --emit-llvm -o "$work/inline.ll" "$src"
test "$(grep -c '^define .* alwaysinline {' "$work/inline.ll")" = 2
test "$(grep -c 'alwaysinline' "$work/inline.ll")" = 2

src=test/rebuild/run/storage.jiang
for stage in sema core llvm; do
  "$JIANGC" "--dump-$stage" -o "$work/storage-$stage.txt" "$src"
done
grep -q 'jiang.place.parameter(' "$work/storage-sema.txt"
grep -q 'jiang.place.local(' "$work/storage-sema.txt"
grep -q 'jiang.ownership.copy(' "$work/storage-sema.txt"
grep -q 'jiang.place.store(' "$work/storage-sema.txt"
for op in alloc_init load store; do
  grep -q "core.mem.$op(" "$work/storage-core.txt"
  grep -q "llvm.$op(" "$work/storage-llvm.txt"
done
if grep -Eq '(jiang[.](place|ownership)|core[.]mem)[.][a-z_]+\(' "$work/storage-llvm.txt"; then
  echo "unexpected storage operation after LLVM conversion" >&2
  exit 1
fi

for n in 42 7; do
  printf 'Int main() { return %s; }\n' "$n" > "$work/input.jiang"
  "$JIANGC" --linker "$LLVM_CLANG" -o "$work/main" "$work/input.jiang"
  code=0
  "$work/main" || code=$?
  test "$code" = "$n"
done
if "$JIANGC" -o "$work/invalid" test/rebuild/fail/unsupported.jiang 2>"$work/diagnostic"; then exit 1; fi
test ! -e "$work/invalid"
grep -q 'unsupported.jiang:5:21' "$work/diagnostic"
grep -qx lambda_expected_callable_type "$work/diagnostic"
echo "PASS compiler stages, native link, edit and diagnostic ($work)"
