#!/usr/bin/env bash
# 独立验证前端边界。完整语言回归仍由 test_rebuild.sh 负责。
set -euo pipefail
cd "$(dirname "$0")/.."
export BOOTSTRAP_RELEASE_VERSION="${BOOTSTRAP_RELEASE_VERSION:-0.7.0-bootstrap}"
export BOOTSTRAP_BIN="${BOOTSTRAP_BIN:-$PWD/build/rebuild-0.7/bootstrap/bin/jiangc.next}"
BUILD_DIR="${BUILD_DIR:-$PWD/build}"
export JIANGC="${JIANGC:-$BUILD_DIR/bin/jiangc.next}"
export TEST_WORK_ROOT="$BUILD_DIR/direct"
mkdir -p "$TEST_WORK_ROOT"
work="$(mktemp -d "$TEST_WORK_ROOT/frontend.XXXXXX")"
source script/llvm_env.sh
if [ "$(uname -s)" = Darwin ]; then jiang_ensure_build_helper; fi

# 隔离检查只读取源码副本。与独立编译器的用例并行，单任务模式仍按顺序执行。
check_isolated_frontend() (
  isolated="$work/isolated"
  mkdir "$isolated"
  tar -cf - package.jiang src/std src/lang/{doc/scan,package/convert}.jiang \
    src/compiler/{jiangc,core,source,diagnostic,build/sdk,driver/cli,source/store}.jiang \
    src/compiler/diagnostic/{reporter,source_map}.jiang \
    src/compiler/{core,dialect,ir,lexical,pipeline,runtime,support,system} | tar -xf - -C "$isolated"
  cd "$isolated"
  "$BOOTSTRAP_BIN" --check src/compiler/jiangc.jiang
)

if [ "${TEST_JOBS:-}" = 1 ]; then
  check_isolated_frontend
else
  check_isolated_frontend &
  isolation_pid=$!
  # 用例提前失败时也等待种子退出，保证返回后可以安全开始下一批构建。
  trap 'wait "$isolation_pid" || true' EXIT
fi

cases='(direct_ir_[^/]*|bound_field_missing_(direct|alias|branch|empty|wrong|slice)|return_int|intcast|integer_range)'
cases+="|(run|fail)/recursive_record_[^/]*"
cases="$cases|fail/optional_(coverage|duplicate|recursive|mismatch)|fail/variant_clear"
cases="$cases|fail/switch_(initialization|duplicate_else|literal)"
cases="$cases|fail/optional_(arity|none_payload)|fail/variant_(readonly|uninit)|fail/sum_(optional|some)_escape"
cases="$cases|run/range|fail/array_loop_binding|fail/view_field_loop_(shared|array)"
cases="$cases|integer_ops|negative_shift|large_shift|zero_divisor|signed_div_overflow|signed_rem_overflow|shift_amount"
cases="$cases|bound_field_(direct|source|noop|extern_x|extern_y|package/main)|direct_ir_(packages|slice_package)/main"
cases="$cases|view_field_(dupe|borrowed|readonly|noncopy|narrow|array|escape|parent|second|mixed|source_moved)"
cases="$cases|view_field_shared_(child|parent|ref)|package_(dependency|name|root|self|version)/main"
cases="$cases|where_(stable|conflict|name|unknown|move|positive_missing|negative_int|negative_known|borrow)|intent_fixed"
cases="$cases|trait_(copy|late_copy|cycle|parent_negative|pinned_parent|conflict|list)|where_(late|polarity|no_mutable)"
cases="$cases|trait_(borrow|module|mutable|duplicate|missing_bound|unmarked|visibility|cross_module)"
cases="$cases|trait_(parent_missing|receiver|static_mismatch|wrong|self_nominal|static)"
cases="$cases|extension_(ambiguity|distinct|repeated|default|forward|generic|repeated_valid|self_type|shared)"
cases="$cases|fail/specialization_extension_(ambiguous|effect|explicit_tie|initializer|integer_overflow)"
cases="$cases|fail/specialization_extension_(invalid_default|life|method_arity|method_tie|mismatch|overload_tie)"
cases="$cases|run/specialization_extension_(aggregate|changed|cycle|defaults|explicit_float|explicit_integer)"
cases="$cases|run/specialization_extension_(float|integer|integer_layout|labels|loop|method|overloads|priority)"
cases="$cases|run/specialization_extension_method_(constraint|explicit|mixed|overload|priority|single)"
cases="$cases|run/specialization_extension_(ranks|reorder|result|selection|unsafe)"
cases="$cases|trait_(defaults|invalid_default)"
cases="$cases|record_default_(cycle|type)"
cases="$cases|where_shape_(identity|wrong_pair|unused|nested|negative|array|overload)|conformance_where"
cases="$cases|conformance_(forward|inherent|nested|priority|reexport|static|builtin|cycle|hidden|implicit|method_only)"
cases="$cases|conformance_(missing|negative_cycle|nontrait|overlap|private_inherent|public_trait|unknown|wrong)"
cases="$cases|trait_record|generic_method_(mut|recursive|static|bad_source|receiver|receiver_type|duplicate|immutable|plain)"
cases="$cases|overload_(constraints|module|nominal|demand|generic_tie|lifetime|permission)"
cases="$cases|overload_(positional|private|result|unknown)|trait_overload|constructor_recursive_default"
cases="$cases|fail/constructor_(branch|compound|default|early|hidden|loop|maybe|method|nested|private|read|receiver|return|twice)"
cases="$cases|fail/constructor_(unused_default|value)|fail/initlife_[^/]*|init_infer_context"
cases="$cases|assertion_(arity|duplicate|missing|type|unknown|empty|generic|shadow)"
cases="$cases|direct_ir_api_[^/]*/main|package_export_(alias|signature)/main"
cases="$cases|surface_(alias|bound|condition|input|negative|output|parameter|parent|projection|requirement)/main"
cases="$cases|fail/sum_(broadcast|cell_escape|change_escape|dangling|dependency|enum_loop_escape|flat|hidden)"
cases="$cases|fail/sum_(missing|unknown|wrong_case|wrong_parameter)|fail/generic_sum_(escape|mixed_invalid)"
cases+="|run/generic_sum_(array|context|deferred|drop|forward|isolated|mixed|nested|region|tag)"
cases+="|fail/generic_sum_(arity|bad_bound|const_identity|duplicate|fixed_duplicate|recursive|symbolic_type)"
cases+="|fail/generic_sum_(type_identity|unknown|unused|wrong_case)|fail/specialization_enum_range"
cases+="|run/specialization_enum_(drop|layout|tag)|run/sentinel_variant_(generic|owner)"
cases+="|run/variant_layout|fail/variant_rebind|run/owned_slice_[^/]*"
cases+="|fail/(where_oversized|extent_overflow|const_param_overflow)"
cases+="|run/(product_array_return|specialization_array_loans)"
cases+="|fail/specialization_array_(contract|dynamic|escape|write)"
cases+="|fail/specialization_(array_composite|partial_array)_layout"
cases+="|fail/owner_loan_[^/]*|run/owner_loan_[^/]*"
cases+="|run/referent_short|fail/referent_(long|shared_out|shared_set|array)"
cases+="|fail/specialization_raw_[^/]*|run/specialization_raw_composite"
cases+="|(run|fail)/extern_[^/]*|fail/extension_enum_conflict|fail/unsafe_scope"
cases+="|fail/specialization_projection_(index|range|owner)_bad|run/specialization_projection_drop"
cases+="|(run|fail)/slice_plain[^/]*"
cases+="|run/buffer_[^/]*|fail/buffer_[^/]*|run/slice_cast_[^/]*|fail/slice_cast_[^/]*"
cases+="|fail/owned_slice_dead|run/(pointer_number|literal_array_address|literal_scalar|literal_cast_plain)"
cases+="|fail/(pointer_number_const|literal_ptr_lifetime)"
cases+="|fail/owned_slice_(borrow|bounds|copy|cut|element|end_live|escape|fixed|global|immutable|live)"
cases+="|fail/owned_slice_(move|negative|nested_move|read|replace|rhs|temporary|write)"
cases+="|run/sentinel_product_owner(_param)?|run/slice_param_(forward|mut|nested|owner|poly|typed)"
cases+="|fail/slice_param_(drop|escape|identity|mixed|shadow|wrong)|fail/extent_sentinel_(identity|shadow|type)"
cases+="|run/literal_(byte_end|terminated)|fail/literal_range|(run|fail)/optional_reference_region"
cases+="|run/specialization_(local_layout|storage)|fail/specialization_delayed_unused"
cases="$cases|direct_ir_const_module/main|run/sum_(cell|change|clear|empty|empty_return|enum|enum_loop|enum_nested)"
cases="$cases|run/sum_(independent|mixed|optional|optional_slice|select|slice|some)"
cases="$cases|run/slice_leaf_(empty|frozen|function|import|module|nested|record|selected)"
cases+="|run/static_(forward|init|shadow|types|unselected)"
cases+="|run/static_ref_(access|both|conditional|late_write|module|nested|nested_mutable|no_storage)"
cases+="|run/static_ref_(projection|root_swap|slice_index|through|top_block)"
cases+="|fail/static_(collision|immutable|local|read|self|type|write)"
cases+="|fail/static_ref_(alternate|const_cycle|const_ref|const_ref_read|copy|incompatible|local_const|oob)"
cases+="|fail/static_ref_(rt_index|rt_read|rt_write|runtime_read|scratch|shadow|short|write|mut|write_ref)"
cases+="|fail/(slice_leaf_runtime|view_alias_global|array_readonly|loan_readonly)"
cases+="|run/(array_empty|array_index|array_loop|array_method|constructor_order|method_order|record_order)"
cases+="|run/(optional_coalesce|payload_conditions|payload_order)"
cases+="|run/specialization_extension_(deferred|effects|loans|mixed)"
cases+="|fail/specialization_extension_default_(alias|unused)"
cases+="|run/specialization_extension_(owner|shape_owner|cleanup|transfer)"
cases+="|run/specialization_(array_composite_drop|array_drop|cleanup)"
cases+="|(run|fail)/specialization_(destination|dropwrite|pincall|pinned|variant_place)[^/]*"
cases+="|fail/(path_pinned|specialization_fixed_move_order)"
cases+="|fail/specialization_array_drop(_index)?|(run|fail)/specialization_cleanup_order"
cases+="|fail/specialization_(projected_contract|projected_slice|reborrow_write)"
cases+="|fail/specialization_(box_mixed|fold_handle_alias|fold_handle_write|reborrow_explicit)"
cases+="|run/specialization_slot_read"
cases+="|run/specialization_(fold_handle|narrow|reborrow|reborrow_calls|reborrow_mixed|parameter_rebind)"
cases+="|run/specialization_permissions(_pair)?|fail/specialization_permissions_conflict"
cases+="|(run|fail)/specialization_local_record|run/specialization_box_payload"
cases+="|fail/slice_self_(alias|bare|binding|box|consume|dangling|escape|hidden|mismatch|move|move_slot)"
cases+="|fail/slice_self_(nested|overlap|readonly)"
cases+="|run/slice_self_(borrow|forward|generic|generic_mut|length|local|mutate|order|owned_result|owner)"
cases+="|run/slice_self_(plain|priority|read|sentinel|suffix|symbol|view)"
cases+="|(run|fail)/origin_[^/]*|run/shared_reborrow|fail/shared_reborrow(_slice)?"
cases+="|run/rebound_(handle|move_slot)|fail/rebound_moved"
cases+="|run/view_field_repack|fail/view_field_(repacked|shared_field)"
cases+="|fail/intent_projected_shared|fail/referent_taken"
cases+="|run/drop_(aggregates|borrow|branch|constructor|dynamic|explicit|expression|loop|module|optional)"
cases+="|run/drop_(overwrite|pinned|return|temporary|variants)"
cases+="|fail/drop_(copy|double|duplicate|nested|partial|ptr_escape|visibility)|fail/view_field_deinit"
cases+="|run/heap_(dealloc|empty|loop|nested|optional|partial|raw|replace|transfer)|fail/heap_raw_expired"
cases+="|run/heap_(access|array|backedge|branch|observe|siblings|temporary|value|write)"
cases+="|fail/heap_(backedge|field_rhs|readonly|ref_escape|ref_move|ref_replace|ref_scope)"
cases+="|fail/heap_(after_free|double_free|field|ref_free|replace_call|replace_parent|set_rhs|wrong_return)"
cases="$cases|run/static_ref_(constructor|field_return|late|payload|slice)"
cases="$cases|run/generic_domain_(compare|extension|forward|order|overload|owner|record|require|require_reverse)"
cases="$cases|run/generic_domain_(layout|require_array|sentinel|shadow|shape)"
cases+="|fail/generic_domain_(length|require_length)"
cases="$cases|fail/generic_domain_(bound|equal|owner|require|types|unused|values?|where)"
cases="$cases|run/enum_arg_(delayed|forward|identity|match|module|order|record|types|where|wide)"
cases="$cases|fail/enum_arg_(arity|bool|constraint|private|shadow|unknown|wrong)"
cases+="|run/enum_(limits|modules|storage)|fail/enum_(missing|order|private|unsigned_negative)"
cases="$cases|const_shape_[^/]*|run/const_nominal|fail/const_nominal_(argument|count|owner)"
cases+="|run/const_product_(bytes|text)|run/where_shape_(string|named_string|suffix|direct_float|floating)"
cases+="|run/(specialization_static_bytes|specialization_float|const_param_character|comptime_template_scalar)"
cases+="|run/(literal_byte|floating|float_(casts|infinity|nan|negative|overflow|special|underflow)|overload_numeric)"
cases+="|fail/float_(compound|main|mixed|mod|not|shift)|fail/literal_(arith|byte_variable|cast|non_ascii|wide_byte)"
cases+="|run/sentinel_product_(argument|constant|empty|float|identity|layout|local|nested|slice|tag|tuple)"
cases+="|fail/sentinel_product_(argument_mismatch|move|nominal|value)"
cases="$cases|run/const_product_(array|dependent|empty|equal|identity|index|mixed|nested"
cases+="|nominal|record|shadow|tail|tuple)"
cases="$cases|fail/const_product_(element|length|mismatch|runtime|type)"
cases="$cases|run/sentinel_variant_(direct|identity|none|null|optional|pair|pattern|payload|relay|slice)"
cases="$cases|fail/sentinel_variant_(member|move|nominal|value)"
cases="$cases|run/const_param_(module|predicate|relay)|fail/const_param_(equal|negative|predicate|relay|truncate)"
cases="$cases|run/(generic_method_constant|require_constant|pattern_count_where|where_shape_constant)"
cases="$cases|fail/(generic_method_where|nominal_constraint|require_predicate|require_mismatch)"
cases="$cases|run/const_param_(scalars|evaluate|mixed|duplicate|negative|local|typed|order|array|array_eval|empty)"
cases="$cases|fail/const_param_(bool|constant_type|forward|missing|range|runtime|conflict|type|index|length|overflow)|fail/path_index"
cases+="|fail/(specialization_local_layout|specialization_extent|literal_end_borrow|literal_end_write)"
cases+="|fail/(extent_sentinel_bounds|sentinel_product_write_mismatch)|const_param_sentinel"
cases+="|run/(specialization_extent|sentinel_product_field|sentinel_product_write)"
cases+="|fail/raw_fn_[^/]*|run/raw_fn_(arguments|array|borrow|context|eval|field|higher|infer|local|method)"
cases+="|run/raw_fn_(mutable|names|optional|order|reborrow|zero)"
cases+="|fail/fn_effect_(conversion|erase|escape|inferred|returned|select)"
cases+="|run/fn_effect_(eval|generic|match|mutate|overload|result)"
cases+="|fail/pointer_write_(bad_return|dead_field|dead_return|expired|mismatch|missing_new|missing_original)"
cases+="|fail/pointer_write_(overwrite|recursive|unsafe|wrong_bound)"
cases+="|run/pointer_write_(alias|bound|branch|cleared|conditional|effect|exchange|explicit)"
cases+="|run/pointer_write_(later|method|ordered|read|static)"
cases+="|fail/named_callback_(cross|dead|duplicate|empty|erased|storage|unknown|unsafe|write)"
cases+="|fail/named_callback_(wrong_bound|wrong_return|wrong_source)"
cases+="|run/named_callback_(apply|bounds|closure|effect|field|forward|generic|infer|pair|returned|scalar)"
cases+="|fail/pointer_write_(expired_forward|hold|inside)|run/pointer_write_template"
cases+="|run/lambda_(eval|mutable|nested)|run/named_callback_lambda|fail/named_callback_wrong_lambda"
cases+="|fail/lambda_(borrow|capture_callback|capture_nested|capture_self|capture_shadow|capture_write)"
cases+="|fail/lambda_(comptime_capture|duplicate|escape|missing|optional|writeback)"
cases+="|run/lambda_(generic|module|overload|static|trailing)|fail/lambda_ambiguity"
cases="$cases|run/pattern_(forward|length|nested|sentinel)"
cases="$cases|fail/assoc_(ambiguous|conflict|duplicate|inherit_duplicate|isolate|mismatch|missing)"
cases="$cases|fail/assoc_(nested_wrong|nominal_wrong|projection)|fail/surface_associated/main"
cases="$cases|fail/associated_const_(ambiguous|bad_default|conflict|duplicate|enum_missing|foreign|mismatch|missing)"
cases="$cases|fail/associated_const_(override|unknown_case|unknown_value|wrong_type)"
cases="$cases|run/assoc_(borrow|container|cross|generic_method|generic_value|inherited|method|nested|pattern|qualified)"
cases+="|run/associated_(type_default|recursive)|check/associated_forward_parameter|check/contiguous_core"
cases="$cases|run/associated_const_(generic|enum_generic|extension)"
cases="$cases|run/(pattern_nominal|nominal_method|where_shape_extension|where_shape_mixed)"
cases="$cases|run/associated_const_(boolean|diamond|dispatch|enum|forward|modules|projection|qualified|shared)"
cases="$cases|run/trait_assoc_nested|run/assoc_(defaults|same|sibling|unbound)"
cases="$cases|(run|fail)/refine_[^/]*"
cases+="|run/(module_conditional(_forward)?|extent_modules|record_conditional|trait_conditional|tuple_module|conformance_conditional)"
cases+="|fail/module_conditional_(type|private|missing)"
cases+="|run/((build|enum)_conditional|generic_member_parameter|implicit_executor|prelude_explicit_first)"
cases+="|fail/(private_function_reexport|generic_member_shadow_unused)"
cases+="|run/(param_alias|prelude_storage|prelude_shadow)|fail/(param_alias_(closed|missing)|prelude_hidden)"
cases+="|(run|fail)/(associated_method_conditions|array_field_region)"
cases+="|(run|fail)/receiver_bounds_[^/]*|fail/array_field_escape"
cases+="|(run|fail)/(hash|sendable)_[^/]*"
cases+="|fail/(equality_(condition|forward|missing|negative|requirement|signature))"
cases+="|(run|fail)/contiguous_[^/]*|fail/specialization_contiguous_[^/]*|fail/specialization_callback_layout"
cases+="|run/specialization_contiguous_(array|control|dispatch|element|indexed|owner|slice)"
cases+="|run/(assoc_iterator|assoc_sequence|specialization_iterator|specialization_iterator_drop)"
cases+="|run/iteration_(collection|extensions|generic|narrow|priority|ref_source|temporary)"
cases+="|fail/iteration_(element|fake|mismatch|not_public|precondition|readonly|receiver|temp_escape)"
cases+="|(run|fail)/receiver_source_[^/]*|run/iteration_(borrowed|stored)|fail/iteration_(escape|cursor_escape)"
cases+="|fail/iteration_raw|run/iteration_continuous"
cases+="|run/equality_scope|fail/specialization_default(s_unused|_regions)"
cases+="|run/closure_(binding_receiver|binding_shadow|environment|exclusive|forward|loops|nested_snapshot|overload|patterns)"
cases+="|fail/closure_(implicit_write|result_parameter|signature)|fail/callable_escape_(array|generic|record|write)"
cases+="|(run|fail)/foreign_(function|global)_[^/]*"
cases+="|(run|fail)/optional_chain(_receiver|_unsafe)?|run/(generic_method_chain|array_optional|sum_optional_select)"
TEST_ROOT=test/rebuild TEST_FILTER="/($cases)\.jiang$" bash script/test.sh
cases='type/fail/bodyless_extend_core_only|runtime/run/main_return_code|type/fail/main_parameter_not_supported|function/fail/callee_not_function'
cases="$cases|type/check/option_type_sugar|type/fail/some_receiver_type_mismatch|lifetime/check/wrapped_field_region_binding"
cases="$cases|ownership/check/(nested_receiver_arena_value_borrow|disjoint_field_method_borrow)"
cases="$cases|control_flow/fail/(optional_some_keyword_pattern_removed|optional_tuple_nested_payload_pattern)"
cases="$cases|control_flow/fail/switch_alternative_missing"
cases="$cases|control_flow/check/(guard_reference_optional_payload|optional_and_coalesce|optional_while_payload)"
cases="$cases|control_flow/fail/(coalesce_left_not_optional|coalesce_type_mismatch|optional_pattern_requires_optional)"
cases="$cases|control_flow/run/(compound_condition_pattern_binding|optional_while_struct_payload)"
cases="$cases|ownership/check/optional_payload_borrow_pattern|type/check/optional_call_argument_lift"
cases="$cases|lifetime/check/optional_(named_lifetime_projection_copy|receiver_product_return|return_single_source_inferred)"
cases="$cases|lifetime/fail/optional_(receiver_product_mixed_sources|return_local_escape)"
cases="$cases|control_flow/check/for_in_(mutable_binding|slice)|control_flow/fail/for_in_range_bound_type_mismatch"
cases="$cases|generic/run/trait_default_method|type/run/concrete_generic_extension_self"
cases="$cases|generic/check/generic_extend_owner_params"
cases="$cases|generic/fail/extension_(copy_bound_no_nominal_leak|copy_bound_no_sibling_leak|non_movable_bound_transfer)"
cases="$cases|function/check/default_parameter_(explicit_arg|overload_by_type)"
cases="$cases|function/fail/default_parameter_(overload_ambiguous|positional_no_skip|required_missing)"
cases="$cases|function/run/default_parameter_(call|named_reorder|named_skip)"
cases="$cases|control_flow/fail/local_maybe_uninitialized|type/fail/main_return_type_mismatch"
cases="$cases|control_flow/fail/use_before_initialization|ownership/fail/immutable_definite_assignment_reassign"
cases="$cases|import/fail/alias_star_missing|import/fail/alias_star_local"
cases="$cases|import/check/private_dep|import/fail/private_visibility|import/fail/import_not_found"
cases="$cases|package/fail/(dependency_cycle_a|cross_package_file_app|directory_module_bare)/main"
cases="$cases|package/fail/directory_module_(file|foreign_boundary|entry_file|library_path)"
cases="$cases|package/check/(source_dependency_base/base|std/main|tail_cross_module_lib/tail_cross_module_lib)"
cases="$cases|package/run/tail_cross_module_app/main|import/fail/(core_package_user_import|std_internal_file_import)"
cases="$cases|aggregate/check/tuple_literal|control_flow/fail/destructure_duplicate_binding"
cases="$cases|lifetime/fail/tuple_index_(must_be_constant|out_of_bounds)|ownership/check/local_infer_binding"
cases="$cases|ownership/fail/local_infer_(drops_rhs_mutability|requires_initializer)"
cases="$cases|nominal/check/type_identifier_field|nominal/fail/recursive_struct_field"
cases="$cases|nominal/check/struct_default_constructor(_field_defaults)?"
cases="$cases|nominal/fail/struct_default_constructor_(duplicate_field|field_type_mismatch|missing_field)"
cases="$cases|nominal/fail/struct_default_constructor_(positional_arg|unknown_field)"
cases="$cases|import/check/alias_star_(leaf|mid|namespace_path_mid|namespace_public_mid)"
cases="$cases|import/check/import_star_(direct|leaf|mid|private_mid|public_reexport)|import/fail/alias_star_private"
cases="$cases|import/run/alias_star_namespace(_legacy|_public)?"
cases="$cases|package/check/public_api_exported_alias_(app/main|lib/internal|lib/lib)"
cases="$cases|lifetime/check/(borrow_source_write_then_use|return_parameter_reference|return_through_local_reference)"
cases="$cases|lifetime/fail/(explicit_life_restricts_return_sources|return_multiple_sources_need_life)"
cases="$cases|ownership/check/(borrow_reference_basic|mutable_reference_after_last_use|mutable_reference_parameter)"
cases="$cases|ownership/fail/(borrow_return_local_escape|mutable_reference_binding_use_after_move)"
cases="$cases|ownership/fail/mutable_reference_(blocks_source_access|conflicts_with_live_shared|duplicate_call_argument)"
cases="$cases|lifetime/check/(field_lifetime_parameter_inferred|region_field_bindings|region_target_declared_once)"
cases="$cases|lifetime/check/(nominal_without_region_structural_reference|projected_product_value_flow)"
cases="$cases|lifetime/fail/(duplicate_region_name|duplicate_region_attribute|repeated_region_target|dangling_region_name)"
cases="$cases|lifetime/fail/(undeclared_region_name|field_life_requires_region|missing_field_life_binding)"
cases="$cases|lifetime/fail/(field_region_vector_shape_mismatch|field_region_self_binding_rejected|empty_field_life_binding)"
cases="$cases|lifetime/fail/(field_lifetime_local_escape|return_struct_field_local_escape|undeclared_field_life_source)"
cases="$cases|lifetime/fail/(reference_public_region_projection_escape|region_attribute_invalid_target)"
cases="$cases|lifetime/check/(field_sensitive_return_flow|nominal_field_lifetime_relation|field_region_vector_flow)"
cases="$cases|lifetime/check/(public_region_function_contract|fixed_array_constant_index_lifetime)"
cases="$cases|lifetime/fail/(region_outlives_short_source|nominal_field_lifetime_relation)"
cases="$cases|lifetime/fail/(field_sensitive_return_flow_dead_field|field_region_vector_dead_component)"
cases="$cases|ownership/check/mutable_reference_(field_)?call_reborrow"
cases="$cases|lifetime/fail/(fixed_array_runtime_index_lifetime|shared_slice_parent_write)"
cases="$cases|lifetime/fail/copied_shared_reference_parent_write"
cases="$cases|lifetime/run/shared_slice_last_use|lifetime/check/slice_element_region_field_binding"
cases="$cases|lifetime/fail/slice_field_self_binding_rejected"
cases="$cases|lifetime/fail/(implicit_lifetime_zero_inputs|implicit_lifetime_shape_mismatch)"
cases="$cases|lifetime/fail/(incompatible_function_life_shapes|private_field_lifetime_contract)"
cases="$cases|lifetime/check/(flat_lifetime_position_shape|imported_implicit_lifetime_contract)"
cases="$cases|lifetime/fail/(empty_function_life_position|imported_implicit_lifetime_local_escape)"
cases="$cases|lifetime/fail/(lifetime_product_source_shape_mismatch|unknown_lifetime_name)"
cases="$cases|lifetime/check/projected_return_life_target"
cases="$cases|type/fail/(unsafe_call_requires_context|extern_block_requires_unsafe_context)"
cases+="|type/fail/(addr_requires_unsafe_context|forget_requires_movable)|ownership/fail/non_movable_explicit_move"
cases+="|constant/run/numeric_cast_signedness|runtime/run/many_pointer_slice"
cases+="|type/fail/(box_nested_handle|multiple_handle_type)"
cases="$cases|lifetime/check/(canonical_function_life_contract|explicit_multiple_sources_(body|through_local))"
cases="$cases|lifetime/check/(lifetime_region_expressions|multiple_lifetime_annotations)"
cases="$cases|lifetime/check/(imported_tuple_field_region_binding|tuple_field_region_bindings)"
cases="$cases|lifetime/check/(reference_shape_scalar_broadcast|tuple_named_lifetime_contract)"
cases="$cases|lifetime/fail/(duplicate_callable_life_target|duplicate_parameter_lifetime_target)"
cases="$cases|lifetime/fail/overlapping_callable_life_target"
cases="$cases|lifetime/fail/lifetime_meet_(empty_shape|local_escape|source_shape_mismatch)"
cases="$cases|lifetime/fail/(duplicate|empty|incomplete|mixed)_tuple_field_life_(target|binding)"
cases="$cases|lifetime/fail/(field_life_product_shape_mismatch|reference_shape_missing_ref_slot)"
cases="$cases|lifetime/fail/(canonical_(fn|tuple)_positional_lifetime_path|invalid_tuple_lifetime_path)"
cases="$cases|lifetime/fail/(tuple_field_region_(dead_component|unnamed_position)|tuple_unnamed_lifetime_position)"
cases="$cases|generic/run/recursive_instance_worklist|generic/check/copyable_bound_copy"
cases="$cases|generic/fail/generic_non_movable_bound_transfer|ownership/check/move_after_last_ref_use"
cases="$cases|function/fail/empty_array_call_unbound_generic|lifetime/fail/local_slice_projection_escape"
cases="$cases|ownership/fail/(copyable_field_requires_copyable|copyable_requires_movable|default_nominal_requires_move)"
cases="$cases|ownership/fail/(movable_field_requires_movable|movable_trait_does_not_imply_copyable)"
cases="$cases|ownership/fail/(move_before_ref_last_use|non_movable_value_transfer|ownership_non_movable_field_transfer)"
cases="$cases|generic/fail/generic_type_arg_arity_mismatch"
cases="$cases|lifetime/check/generic_(borrow_shape|explicit_region_positional_binding|outlives_structural_shape)"
cases="$cases|lifetime/check/generic_region_(field_binding|shape_substitution)"
cases="$cases|lifetime/check/structural_generic_(composition|lifetime_name|nested_lifetime_name|shape)"
cases="$cases|lifetime/fail/(duplicate_generic_lifetime_name|empty_generic_region_contract|phantom_generic_lifetime_name)"
cases="$cases|lifetime/fail/generic_(borrow_shape_local_escape|nominal_field_lifetime_relation)"
cases="$cases|lifetime/fail/generic_(outlives_structural_shape_escape|region_outlives_violation)"
cases="$cases|lifetime/fail/inferred_region_(missing_binding|parameter_order)"
cases="$cases|lifetime/fail/structural_generic_(lifetime_name_escape|occurrence_wrong_origin)"
cases="$cases|generic/check/(call_and_where|generic_param_duplicate_inline_where_bound|negative_trait_bound)"
cases="$cases|generic/check/negative_mutable_bound|generic/fail/(generic_param_inline_bound_unsatisfied|non_trait_where_bound)"
cases="$cases|generic/fail/(trailing_comma_trait_list|trait_parent_cycle)"
cases="$cases|ownership/fail/(mutable_struct_ref_field_live_ref|self_mutable_receiver_live_ref)"
cases="$cases|ownership/fail/(mutable_receiver_loop_live_borrow|mutable_reference_requirement_not_declared)"
cases="$cases|ownership/fail/(mutable_receiver_conflicts_with_live_shared|mutable_receiver_live_borrow)"
cases="$cases|ownership/fail/(mutable_receiver_and_parameter_self_live_ref)"
cases="$cases|ownership/fail/(mutable_receiver_and_parameter_arg_live_ref)"
cases="$cases|ownership/check/(self_mutable_receiver_after_shared_last_use|self_ref_receiver_keeps_owner)"
cases="$cases|ownership/check/(self_mutable_receiver_after_last_ref_use)"
cases="$cases|ownership/check/(mutable_reference_requirement_declared|self_mutable_receiver)"
cases="$cases|ownership/check/(mutable_receiver_and_parameter_after_last_ref_use)"
cases="$cases|ownership/check/(explicit_self_reference_receiver|mutable_receiver_after_call_destination_reborrow)"
cases="$cases|ownership/check/(borrowed_field_pointee_owner_mutation|explicit_self_receiver)"
cases="$cases|lifetime/fail/(self_lifetime_on_free_function)"
cases="$cases|lifetime/fail/(direct_call_local_receiver_escape|receiver_whole_return_mixed_sources)"
cases="$cases|lifetime/check/(self_and_param_sources_explicit|self_lifetime_return_field_reference)"
cases="$cases|lifetime/check/(implicit_trait_lifetime_contract|return_single_source_inferred)"
cases="$cases|type/check/where_ref_wildcard_pattern"
cases="$cases|generic/check/extension_where_visibility|generic/fail/extension_where_visibility_mismatch"
cases="$cases|generic/fail/(missing_trait_method_impl|unbound_generic_member|trait_method_signature_mismatch)"
cases="$cases|lifetime/check/trait_self_lifetime_contract|lifetime/fail/trait_method_lifetime_contract_mismatch"
cases="$cases|function/run/(reference_return_receiver_method|member_field_method_same_name)"
cases="$cases|generic/check/(trait_static_without_keyword|explicit_self_trait_method)"
cases="$cases|ownership/check/(nested_region_receiver_after_borrow|receiver_region_pointee_method_borrow)"
cases="$cases|ownership/check/(explicit_)?self_move_receiver|ownership/fail/(explicit_)?self_move_receiver_use_after"
cases="$cases|lifetime/check/implicit_(move_receiver_unique_root|reference_receiver_priority)"
cases="$cases|lifetime/fail/(implicit_move_receiver_multiple_roots|self_and_param_sources_need_life)"
cases="$cases|lifetime/check/generic_slice_reference_shape|syntax/check/ref_contextual_keyword"
cases="$cases|nominal/check/(custom_init_constructor|explicit_self_init)|function/check/default_parameter_constructor_named_arg"
cases="$cases|nominal/fail/(named_init_not_unnamed_constructor|custom_init_constructor_arity_mismatch)"
cases="$cases|nominal/fail/(named_init_function_name_conflict|named_init_not_function_value)"
cases="$cases|runtime/run/(std_assert_location|std_assert_message|default_parameter_non_trailing)"
cases="$cases|function/run/(indirect_struct_call_arg|named_argument_equals)|import/run/alias_star"
cases="$cases|ownership/run/trivial_drop_result|package/run/source_dependency_app/main"
cases="$cases|type/check/(borrowed_slice_value_type|builtin_slice_name|ref_slice_value_equivalence)"
cases="$cases|type/check/sentinel_string_handle_type"
cases="$cases|lifetime/check/(reference_public_region_projection|return_parameter_slice|return_slice_through_local)"
cases="$cases|function/fail/plain_expr_statement|type/fail/tuple_type_extend_not_supported"
cases="$cases|package/fail/public_api_unexported_type/main"
cases="$cases|runtime/run/sentinel_string_literal_c_abi|type/run/extension_overload_applicability"
cases="$cases|runtime/run/main_(unit|uint8)_return_code|control_flow/fail/unary_negate_requires_numeric"
cases="$cases|control_flow/check/operators_and_compound_assignment|generic/check/nested_type_args_and_shift"
cases="$cases|control_flow/fail/(bitwise_not_requires_integer|compound_assignment_requires_numeric|guard_else_must_exit)"
cases="$cases|type/fail/(plain_array_to_sentinel_slice|sentinel_slice_to_plain_slice_implicit)"
cases="$cases|function/fail/empty_array_(call_(length|nested_element|slice_storage|unbound_generic)|overload_ambiguous)"
cases="$cases|function/fail/empty_array_nested_overload_ambiguous"
cases="$cases|lifetime/fail/(borrowed_slice_after_owner_scope|local_slice_escape|local_slice_from_local_array_escape)"
cases="$cases|literal/run/(string_line_continuation|string_literal_escape_values)"
cases="$cases|entry/(check|fail|run)/[^/]+"
cases="$cases|control_flow/check/payload_enum_exhaustive_switch|control_flow/fail/payload_enum_non_exhaustive_switch"
cases="$cases|control_flow/fail/switch_alternative_(borrow|missing|modes|names|types)"
cases+="|nominal/(run|fail)/enum_comptime_.*"
cases+="|runtime/run/owned_sentinel_slice_(borrow|drop_free)|runtime/run/(raw_pointer_null_compare|ptr_intrinsic_sources)"
cases+="|constant/fail/global_const_(element_pointer|slice)_reinitialized"
cases+="|generic/fail/negative_mutable_bound_(rejects_mutable|struct)"
cases+="|ownership/fail/optional_payload_value_binding_requires_borrow|type/fail/fn_type_extend_not_supported"
cases+="|type/check/ref_intrinsic_handle_identity"
cases+="|type/fail/extern_c_requires_unsafe_context|ownership/fail/drop_use_after_move"
cases+="|type/fail/(alloc_count_type_mismatch|dealloc_requires_unsafe_context|raw_pointer_index_requires_unsafe)"
cases+="|runtime/run/owned_slice_(borrow|drop_elements|value_new)"
cases+="|constant/fail/global_const_slice_escape|type/fail/pointer_set_type_mismatch"
cases="$cases|nominal/check/(enum_variants|enum_variant_constructor|payload_enum_discriminants)"
cases="$cases|nominal/fail/(payload_)?enum_duplicate_discriminant|nominal/fail/recursive_(enum_payload|payload_enum)"
cases="$cases|nominal/fail/payload_enum_(constructor_type_mismatch|pattern_type_mismatch|underlying_type)"
cases="$cases|nominal/run/payload_enum_discriminant_conversion|function/run/large_enum_(array_copy|by_value)"
cases="$cases|ownership/check/(enum_default_copyable|payload_enum_borrow_pattern)|package/check/payload_enum_lib/lib"
cases="$cases|lifetime/check/(enum_adt_region_field_binding|payload_enum_region_field_binding|field_region_vector_bindings)"
cases="$cases|lifetime/fail/(enum_adt|payload_enum)(_tuple)?(_payload)?_local_escape"
cases="$cases|lifetime/fail/(enum_array_slice_payload_escape|generic_outlives_product_binding)"
cases="$cases|lifetime/check/inferred_region_(shape|empty_position)|lifetime/fail/invalid_inferred_region_source"
cases="$cases|lifetime/fail/inferred_region_(default_escape|empty_position_mismatch)"
cases="$cases|lifetime/fail/field_life_(expression_self_not_allowed|meet_shape_mismatch)"
cases="$cases|comptime/fail/(top_level_assert|inactive_branch_type_error)|import/check/local_value_shadows_module"
cases="$cases|comptime/run/(inactive_branch_assert|top_level_local_statement)"
cases+="|constant/fail/global_static_initializer_(assert|call|runtime_read)"
cases+="|runtime/run/global_(array_variable_index|duplicate_symbol_names|variable_read_write)"
cases+="|import/check/global_symbol_(a|b)|nominal/check/declarations|ownership/check/mutable_binding_name_suffix"
cases+="|lifetime/check/parameter_lifetime_constraint|control_flow/run/index_evaluation"
cases+="|function/run/default_parameter_expression|generic/fail/const_generic_value_arg_global_not_const"
cases+="|generic/fail/(array_count_local_value_not_const_generic|const_generic_value_arg_string_literal)"
cases+="|literal/fail/(bool_literal_to_int|char_literal_to_int|float_literal_to_int|string_literal_to_(array|int))"
cases+="|aggregate/fail/(array_length_inference_requires_array_initializer|array_literal_element_type_mismatch)"
cases+="|type/fail/(effect_requires_function_type|reference_type_removed|sentinel_literal_must_match_element)"
cases+="|type/fail/sentinel_value_out_of_range"
cases="$cases|constant/(check|run)/global_const_(call_initializer|control_flow|custom_init|literal)"
cases="$cases|constant/fail/(comptime_(branch_quota|recursion_limit)|recursive_global_const(_function|_transitive)?)"
cases="$cases|constant/fail/global_const_(bodyless_call|indirect_borrow_escape|mutable_reference|reference_local_escape)"
cases="$cases|constant/fail/global_const_(slice_view_bounds|string_(past_borrow|sentinel_bounds|slice_bounds))"
cases="$cases|constant/run/(comptime_finite_recursion|global_const_(aggregate_argument|enum_equality|extension_getter))"
cases="$cases|control_flow/run/(payload_pattern_conditions|switch_alternative_bindings)"
cases="$cases|comptime/check/default_constructor_enum_const|import/check/alias_import_leaf"
cases="$cases|constant/run/global_const_(struct_slice|string_slice_result)|lifetime/run/global_slice_projection"
cases="$cases|constant/fail/(comptime_block_runtime|local_const_(assignment|destructure|mutable|runtime))"
cases="$cases|constant/run/comptime_block_(aggregate|const_context|nested|return|statement|value)"
cases="$cases|constant/run/local_const_(aggregate|block|value)"
cases="$cases|comptime/check/comptime_identifier_names|comptime/run/(local_eval|top_level_scope)"
cases="$cases|generic/run/const_generic_(array_identity|canonical_where|deinit_instance|mixed_arg_order)"
cases="$cases|generic/run/const_generic_struct_(field|param)_identity"
cases="$cases|generic/run/const_generic_enum_value|import/check/import_star_alias_parent(_reexport|/leaf)?"
cases="$cases|generic/check/const_where_expected_member|generic/fail/(const_where_value_mismatch|where_const_call_pair)"
cases="$cases|generic/run/where_dependent_named_value|generic/fail/sentinel_const_non_copyable_element"
cases="$cases|generic/fail/where_mixed_arguments_(binding|const|type|named)"
cases="$cases|generic/fail/where_dependent_const_pattern_(bool_as_int|type|value|float|null|string)"
cases="$cases|generic/check/const_generic_(array_where_pattern|constraint_syntax)"
cases="$cases|package/check/source_const_generic_(app/main|lib/cg)|package/run/source_const_generic_app/main"
cases="$cases|generic/check/const_generic_(array_syntax|sentinel_array_syntax|value_type_arg|decl_scope)"
cases="$cases|generic/check/const_generic_param_decl|comptime/check/const_generic_function_binding"
cases="$cases|generic/fail/(const_generic_param_type_position|conflicting_const_constraint)"
cases="$cases|constant/fail/local_const_generic_runtime"
cases="$cases|constant/run/local_const_generic_argument|generic/run/const_generic_(forwarding|array_param_identity)"
cases="$cases|constant/run/(comptime_block_generic|local_const_generic(_aggregate|_array|_closed)?)"
cases+="|type/check/type_info_implicit_ops|runtime/run/sentinel_type_size"
cases+="|constant/run/(const_array_names|local_const_generic_type)"
cases+="|generic/check/(where_array_wildcard|const_generic_sentinel_slice_syntax)"
cases+="|generic/fail/where_array_wildcard_element|generic/run/const_generic_sentinel_slice_identity"
cases+="|constant/fail/const_array_(negative|bool|runtime_shadow)"
cases+="|constant/run/const_array_(generic_local|generic_sentinel|nested_dependency|type_argument)"
cases+="|constant/run/const_nested_type_argument|function/check/mutable_binding_not_in_signature"
cases+="|function/run/(function_pointer_overload|self_method_function_pointer)"
cases+="|lifetime/fail/(callback_contract_only_overload|rawfn_named_lifetime_contract_mismatch)"
cases+="|lifetime/check/imported_explicit_empty_lifetime_contract|constant/fail/global_const_indirect_recursion"
cases+="|function/run/lambda_rawfn|constant/run/global_const_indirect_call"
cases+="|function/fail/lambda_(arity|expected_type_required|rawfn_captures|rawfn_implicit_capture|return_type_mismatch)"
cases+="|function/fail/lambda_capture_(initializer_removed|requires_name|type_removed)"
cases+="|literal/fail/invalid_char_contents|function/fail/trailing_closure_(last_parameter_type|multiple)"
cases+="|import/check/(alias_import_(expression|public|reexport|forward|return|comptime)|alias_star_conditional_mid)"
cases+="|import/run/(alias_star_(forward_const|namespace_conditional)|alias_member_(namespace|nested))"
cases+="|coroutine/check/sendable_unsafe_conformance|coroutine/fail/unsafe_extension_non_sendable"
cases+="|coroutine/fail/sendable_(aggregate_field|raw_pointer)_unsatisfied"
cases+="|import/check/public_alias_same_name(_leaf)?"
cases+="|import/fail/(alias_import_statement_scope|alias_star_(member|namespace_path_private))"
cases+="|import/run/alias_(import_selected|star_conditional(_public)?|star_namespace_(conditional|path))"
cases+="|import/check/alias_member_(public|private)_leaf|import/fail/alias_member_(duplicate|private|no_leak)"
cases+="|import/run/alias_member_(enum|extension|namespace|nested|public|trait|type)"
cases+="|nominal/check/nested_nominal_members|package/check/nested_nominal_(app/main|dep/lib)"
cases="$cases|generic/check/(const_generic_array_extension|trailing_comma)"
cases="$cases|syntax/check/keyword_options|type/check/extern_c_(block_)?unsafe_context"
cases="$cases|generic/check/associated_const_(decl|trait_binding_call|trait_default)"
cases="$cases|generic/check/associated_type_(nested_signature|struct_direct_impl)"
cases="$cases|generic/check/(trait_list_assoc_binding|where_trait_assoc_binding_call)"
cases="$cases|generic/fail/(associated_const_trait_binding_call_mismatch|associated_constraint_requires_trait)"
cases="$cases|generic/fail/(associated_type_bound_not_satisfied|missing_associated_(const|type)_impl)"
cases="$cases|generic/fail/(projected_associated_type_missing|trait_bound_assoc_binding_missing)"
cases="$cases|generic/fail/(trait_companion_associated_(any|receiver|vtable)|where_trait_assoc_binding_call_mismatch)"
cases="$cases|lifetime/check/trait_associated_lifetime_contract"
cases+="|literal/check/string_and_char_escape_tokens|runtime/run/float16_builtin"
cases+="|constant/run/global_const_(float|numeric_cast)|constant/fail/float_cast_(infinity|nan|overflow)"
cases+="|generic/fail/array_count_requires_const_generic"
cases+="|function/check/((imported_|partial_)?fn_contract_names|lambda_fn_(borrow_binding_|explicit_)?capture)"
cases+="|function/run/lambda_fn(_(capture|enum_capture|struct_capture|param_call_lifetime))?"
cases+="|function/run/lambda_fn_(implicit_owner_reference|raw_pointer|scalar_reference)_capture(_value)?"
cases+="|function/run/lambda_fn_(explicit_and_implicit|explicit_borrow|explicit_mutable_borrow_slot)_capture"
cases+="|function/run/lambda_fn_(inferred_mutable|mutable|mutable_reference_explicit|mutable_reference_reborrow)_capture"
cases+="|function/fail/(duplicate_fn_contract_name|fn_copy_requires_move|fn_ptr_unsupported)"
cases+="|function/fail/lambda_fn_(inner_scope_capture_escape|mutable_capture_live_ref|owned_implicit_ref_capture_escape)"
cases+="|function/fail/lambda_fn_(mutable_capture_requirement_not_declared|return_noncapturing)"
cases+="|function/fail/lambda_fn_return_(array|capture|explicit_ref_capture|field_capture|holder_capture|local)_escape"
cases+="|function/fail/lambda_fn_return_(optional|snapshot_capture|tuple)_escape"
cases+="|lifetime/check/raw_pointer_logical_storage|lifetime/fail/(imported_)?raw_pointer_generic_outlives_escape"
cases+="|lifetime/check/callable_field_region_bindings|lifetime/fail/callable_field_[^/]*"
cases+="|function/check/inline_attribute|function/fail/inline_attribute_(mode|trait_signature)"
cases+="|type/fail/inline_attribute_struct|type/check/(sentinel_pointer_intrinsic_ops|type_pattern_extension_targets)"
cases+="|comptime/check/(build_(target|mode)_public_const|comptime_target_select)|runtime/run/std_build_mode"
cases+="|comptime/fail/(comptime_condition_not_bool|inactive_branch_syntax_error)"
cases+="|constant/fail/extern_builtin_user_source"
TEST_ROOT=test/lang TEST_FILTER="/($cases)\.jiang$" bash script/test.sh

# 同一份源码按本次构建模式求值，不能沿用种子编译器的构建模式。
printf 'public Int code() { 17 }\n' >"$work/debug.jiang"
printf 'public Int code() { 42 }\n' >"$work/release.jiang"
cat >"$work/mode.jiang" <<'END'
import build;
const Int choice = comptime { if (build.mode == .release) { 42 } else { 17 } };
alias selected = if (build.mode == .release) { import "release.jiang" } else { import "debug.jiang" };
Int main() { assert(selected.code() == choice); choice }
END
for mode in debug release; do
  "$JIANGC" --mode "$mode" -o "$work/$mode" "$work/mode.jiang"
  code=0
  "$work/$mode" || code=$?
  if [ "$mode" = debug ]; then test "$code" = 17; else test "$code" = 42; fi
done

# 两份直接导入一起解析，声明按文件发现顺序和文件内源码顺序发布。
mkdir "$work/parallel"
cat > "$work/parallel/main.jiang" <<'END'
alias a = import "a.jiang";
alias b = import "b.jiang";
Int main() { a.first() + b.last() }
END
cat > "$work/parallel/a.jiang" <<'END'
public Int first() { 10 }
public Int second() { 11 }
END
echo 'public Int last() { 32 }' > "$work/parallel/b.jiang"
"$JIANGC" --dump-resolution -o "$work/parallel.ir" "$work/parallel/main.jiang"
grep -Eo '@[ab]::@(first|second|last)' "$work/parallel.ir" > "$work/order"
printf '%s\n' '@a::@first' '@a::@second' '@b::@last' | diff - "$work/order"

# 首个文件的解析错误优先于后续文件的词法错误。
echo 'public Int broken( {' >> "$work/parallel/a.jiang"
echo 'public Int last() { "' > "$work/parallel/b.jiang"
if "$JIANGC" --check "$work/parallel/main.jiang" 2>"$work/parallel.log"; then exit 1; fi
grep -Fq 'a.jiang:3:' "$work/parallel.log"
grep -Fq 'expected_identifier' "$work/parallel.log"
if grep -Fq 'b.jiang:' "$work/parallel.log"; then exit 1; fi

# 重建声明索引后保留两个隐式模块。
"$JIANGC" --dump-resolution -o "$work/implicit.ir" test/rebuild/run/implicit_executor.jiang
grep -Fq '@<executor>::@<types>::@Domain' "$work/implicit.ir"
grep -Fq '@<traits>::@<types>::@Sendable' "$work/implicit.ir"

# 选择性导入只公开类型，已在当前文件中声明的类型不应触发隐式模块加载。
"$JIANGC" --dump-resolution -o "$work/storage.ir" test/rebuild/run/prelude_storage.jiang
grep -Fq '@<atomic>::@<types>::@Atomic' "$work/storage.ir"
grep -Fq '@<mutex>::@<types>::@Mutex' "$work/storage.ir"
"$JIANGC" --dump-resolution -o "$work/shadow.ir" test/rebuild/run/prelude_shadow.jiang
if grep -Eq '@<(executor|atomic|mutex)>' "$work/shadow.ir"; then exit 1; fi

# 未请求的异步声明仍可参与索引。查询签名时不能将其当作同步函数。
cat >"$work/selected.jiang" <<'END'
async [current] Int pending() { 42 }
Int ready() { 1 }
END
"$JIANGC" --check --function ready "$work/selected.jiang"
if "$JIANGC" --check --function pending "$work/selected.jiang" 2>"$work/pending.log"; then exit 1; fi
grep -q 'unsupported_async_function' "$work/pending.log"

# 链接索引保留唯一的已定义函数。显式声明不再额外生成 declare。
"$JIANGC" --dump-resolution -o "$work/export.ir" test/rebuild/run/foreign_function_export.jiang
test "$(grep -Fc 'jiang.sema.external() #builtin.jiang_increment ' "$work/export.ir")" = 1
"$JIANGC" --emit-llvm -o "$work/export.ll" test/rebuild/run/foreign_function_export.jiang
for symbol in jiang_increment jiang_hook jiang_launch; do
  test "$(grep -Fc "define i64 @\"$symbol\"(" "$work/export.ll")" = 1
  if grep -Fq "declare i64 @\"$symbol\"(" "$work/export.ll"; then exit 1; fi
done

# 多个模块中的声明共享同一数据符号。宿主仍可更新只读外部变量。
"$JIANGC" --dump-resolution -o "$work/data.ir" test/rebuild/run/foreign_global_paths.jiang
test "$(grep -Fc 'jiang.sema.external() #builtin.ffi_count #core.mem.binding<' "$work/data.ir")" = 1
"$JIANGC" --emit-llvm -o "$work/data.ll" test/rebuild/run/foreign_global_paths.jiang
test "$(grep -Fxc '@"ffi_count" = external global i64' "$work/data.ll")" = 1
"$JIANGC" --emit-llvm -o "$work/status.ll" test/rebuild/run/foreign_global_storage.jiang
grep -Fxq '@"status" = external global i64' "$work/status.ll"

# 外部链接可能混合函数、外部变量和未被源码引用的导出。跨批读取应保持顺序和唯一性。
for count in 1 3 4 5 8 9 33; do
  {
    for ((i = 0; i < count; i++)); do
      printf '@link_symbol("export_%d") public Int value_%d! = %d;\n' "$i" "$i" "$i"
      printf 'extern [C] Int ignore_%d;\n' "$i"
      printf 'extern [C] Int helper_%d();\n' "$i"
    done
    echo 'Int main() { 42 }'
  } > "$work/exports.jiang"
  "$JIANGC" --emit-llvm -o "$work/exports.ll" "$work/exports.jiang"
  if grep -Eq '@"(ignore|helper)_' "$work/exports.ll"; then exit 1; fi
  grep '^@"export_' "$work/exports.ll" > "$work/exports.actual"
  for ((i = 0; i < count; i++)); do
    printf '@"export_%d" = global i64 %d\n' "$i" "$i"
  done > "$work/exports.expected"
  cmp "$work/exports.expected" "$work/exports.actual"
done

# 独立的资源树覆盖工具链内部导入及同名显式依赖，不依赖完整标准库的语义进度。
fixture="$work/resources"
mkdir -p "$fixture/src/compiler" "$fixture/src/std" "$fixture/app" "$fixture/local"
(
  compiler="$(cd "$(dirname "$JIANGC")" && pwd)/jiangc"
  cd "$fixture"
  printf 'public Int read() { 1 }\n' >src/compiler/core.jiang
  # 内建函数允许核心库通过公开别名转发，无需实例化函数体。
  cat >src/compiler/sample.jiang <<'END'
extern [builtin] Int primitive(Int x);
public alias api = primitive;
Int ready() { 42 }
END
  "$compiler" --dump-resolution --function ready -o builtin.ir src/compiler/sample.jiang
  grep -Fq '#jiang.sema.api, #jiang.sema.primitive> #jiang.sema.target<@primitive>' builtin.ir
  printf 'public Int read() { 2 }\n' >src/compiler/helper.jiang
  printf '#package { name = "std"; root = "std.jiang"; type = .lib; }\n' >src/std/package.jiang
  printf 'public Int read() { 4 }\n' >src/std/build.jiang
  cat >src/std/std.jiang <<'END'
import core;
alias helper = import "../compiler/helper.jiang";
public Int value() { core.read() + helper.read() }
END
  printf 'import std; import build; Int main() { std.value() + build.read() }\n' >app/main.jiang
  "$compiler" --check app/main.jiang
  printf '#package { name = "local"; root = "local.jiang"; }\n' >local/package.jiang
  printf 'public Int local_value() { 42 }\n' >local/local.jiang
  printf '#package { name = "app"; root = "main.jiang"; dependencies { std = "../local"; } }\n' >app/package.jiang
  printf 'import std; Int main() { std.local_value() }\n' >app/main.jiang
  "$compiler" --check app
)

cat >"$work/receiver.jiang" <<'END'
struct Box {
    @life()
    @inline
    public Int@Int read(Self self!) { 42 }
}
END
"$JIANGC" --dump-syntax -o "$work/receiver.syntax" "$work/receiver.jiang"
grep -q 'syntax.error_union<.*syntax.self, 1, 0,.*syntax.inline .*syntax.life' "$work/receiver.syntax"

# 语法转储和定向检查只选择同名顶层函数。语法转储保留尚未解析的调用。
cat >"$work/selection.jiang" <<'END'
struct Box { public Int read(self) { 7 } }
Int read() { missing_name() }
Int main() { 42 }
END
"$JIANGC" --function read --dump-syntax -o "$work/selection.syntax" "$work/selection.jiang"
test "$(grep -c '^jiang.syntax.function(' "$work/selection.syntax")" = 1
grep -q '#jiang.syntax.missing_name' "$work/selection.syntax"
"$JIANGC" --function main --check "$work/selection.jiang"
if "$JIANGC" --function read --check "$work/selection.jiang" 2>"$work/selection.err"; then exit 1; fi
grep -qx unknown_function "$work/selection.err"
if "$JIANGC" --function read --dump-syntax "$work/receiver.jiang" 2>"$work/member.err"; then exit 1; fi
grep -qx unknown_function "$work/member.err"

# 互递归函数可以先发布签名，数组长度依赖两份初值时必须诊断真实求值环。
cat >"$work/mutual.jiang" <<'END'
Int first(Int n) { if n == 0 { return 42; } second(n - 1) }
Int second(Int n) { if n == 0 { return 42; } first(n - 1) }
Int main() { first(5) }
END
"$JIANGC" -o "$work/mutual" "$work/mutual.jiang"
mutual_exit=0
"$work/mutual" || mutual_exit=$?
test "$mutual_exit" = 42

# 未引用声明会改变驻留编号，不能改变可达函数和全局变量的 LLVM 名字。
cat >"$work/private.jiang" <<'END'
Int[2] data! = [40, 2];
Int read(Int i) { data[i] }
Int main() { read(0) + read(1) }
END
{ echo 'Int unused() { 13 }'; cat "$work/private.jiang"; } >"$work/shifted.jiang"
"$JIANGC" --emit-llvm -o "$work/private.ll" "$work/private.jiang"
"$JIANGC" --emit-llvm -o "$work/shifted.ll" "$work/shifted.jiang"
cmp "$work/private.ll" "$work/shifted.ll"

cat >"$work/circular.jiang" <<'END'
Int first() { Int[b] data = [1]; data.length }
Int second() { Int[a] data = [1]; data.length }
const Int a = first();
const Int b = second();
Int main() { first() }
END
if "$JIANGC" --check "$work/circular.jiang" 2>"$work/circular.err"; then exit 1; fi
grep -qx comptime_dependency_cycle "$work/circular.err"
for name in first second; do
  if "$JIANGC" --function "$name" --check "$work/circular.jiang" 2>"$work/circular.err"; then exit 1; fi
  grep -qx comptime_dependency_cycle "$work/circular.err"
done

# 成员种类确定后才区分字段绑定和方法契约，异步选项与错误联合都属于方法签名。
cat > "$work/async-life.jiang" <<'END'
struct Reader {
    @life(a) Int& current;
    @life() public init(self) {}
    @life() deinit(self) {}
    @life()
    async Int@Int read(self) { 42 }
    @life(return: value)
    public async [domain = PageDomainValue] Int& forward(self, Int& value) { value }
}
END
"$JIANGC" --dump-syntax -o "$work/async-life.syntax" "$work/async-life.jiang"
grep 'syntax.record()' "$work/async-life.syntax" | grep -q 'syntax.life<#jiang.syntax.a, 0>'
grep 'syntax.init ' "$work/async-life.syntax" | grep -q 'syntax.life'
grep 'syntax.deinit ' "$work/async-life.syntax" | grep -q 'syntax.life'
grep 'syntax.read ' "$work/async-life.syntax" | grep 'syntax.life' | grep -q 'syntax.async'
grep 'syntax.forward ' "$work/async-life.syntax" | grep 'syntax.life' | grep -q 'syntax.PageDomainValue'

echo 'struct Bad { @life() @life() async Int f(self) { 0 } }' > "$work/duplicate-life.jiang"
if "$JIANGC" --dump-syntax "$work/duplicate-life.jiang" 2>"$work/duplicate-life.err"; then exit 1; fi
grep -qx duplicate_life_attribute "$work/duplicate-life.err"

# 取址不影响调用签名，内联标记只出现在函数定义和可达泛型实例上。
"$JIANGC" --emit-llvm -o "$work/inline.ll" test/rebuild/run/inline_callback.jiang
test "$(grep -c '^define .* alwaysinline {' "$work/inline.ll")" = 2
test "$(grep -c 'alwaysinline' "$work/inline.ll")" = 2
"$JIANGC" --emit-llvm -o "$work/method.ll" test/lang/function/check/inline_attribute.jiang
test "$(grep -c '^define .* alwaysinline {' "$work/method.ll")" = 3

# 确认语法区域、效果和字面量保留到 IR，后续语义支持由独立运行用例验证。
"$JIANGC" --dump-syntax -o "$work/async.syntax" test/lang/coroutine/check/async_domain_context_options.jiang
grep -q 'jiang.syntax.load_page_keyed.*jiang.syntax.async<.*jiang.syntax.PageDomainValue' "$work/async.syntax"
grep -q 'jiang.syntax.lambda() {' "$work/async.syntax"
"$JIANGC" --dump-syntax -o "$work/errors.syntax" test/lang/error_handling/run/errorable_auto_propagation.jiang
grep -q 'jiang.syntax.error_union<' "$work/errors.syntax"
grep -q 'jiang.syntax.throw(' "$work/errors.syntax"
grep -q 'jiang.syntax.try() {' "$work/errors.syntax"
grep -q 'jiang.syntax.catch() #jiang.syntax.input<#jiang.syntax.error,.*jiang.syntax.Int' "$work/errors.syntax"
"$JIANGC" --dump-syntax -o "$work/global.syntax" test/lang/import/check/global_symbol_a.jiang
grep -q 'jiang.syntax.global() #jiang.syntax.input<#jiang.syntax.value, 1,.*jiang.syntax.public {' "$work/global.syntax"
"$JIANGC" --dump-syntax -o "$work/cast.syntax" test/lang/import/check/extern_block.jiang
grep -q 'jiang.syntax.cast(.*jiang.syntax.Int>' "$work/cast.syntax"
"$JIANGC" --dump-syntax -o "$work/float.syntax" test/lang/generic/check/std_floating_point_trait.jiang
grep -q 'jiang.syntax.literal() #jiang.syntax.float<#jiang.syntax.1.5,' "$work/float.syntax"
"$JIANGC" --dump-syntax -o "$work/char.syntax" test/lang/aggregate/check/nested_array_and_tuple_literal.jiang
grep -q 'jiang.syntax.literal() #jiang.syntax.character<#jiang.syntax.x,' "$work/char.syntax"

# 保留两个条件分支和成员所属的命名空间。只有选中的导入边会进入文件加载。
"$JIANGC" --dump-syntax -o "$work/branches.syntax" test/lang/import/run/alias_import_selected.jiang
grep -q 'jiang.syntax.computed_alias() #jiang.syntax.selected' "$work/branches.syntax"
test "$(grep -c 'jiang.syntax.import() #jiang.syntax.import_path' "$work/branches.syntax")" = 2
"$JIANGC" --dump-syntax -o "$work/owners.syntax" test/lang/import/check/alias_member_public_leaf.jiang
grep -q 'selected.*alias_import_leaf.jiang.*jiang.syntax.container<#jiang.syntax.First>' "$work/owners.syntax"
grep -q 'selected.*alias_star_leaf.jiang.*jiang.syntax.container<#jiang.syntax.Second>' "$work/owners.syntax"

# 域种类和关联项路径保留在语法层，尚未参与 Trait 求解。
generic=test/lang/generic/check
"$JIANGC" --dump-syntax -o "$work/domain.syntax" "$generic/associated_const_trait_binding.jiang"
grep -q 'jiang.syntax.named.*jiang.syntax.kind.*jiang.syntax.member.*jiang.syntax.serial' "$work/domain.syntax"
grep -q 'jiang.syntax.associated().*jiang.syntax.ExecutorType.*jiang.syntax.ConcurrentExecutor' "$work/domain.syntax"
"$JIANGC" --dump-syntax -o "$work/assoc.syntax" "$generic/associated_type_where_projection.jiang"
grep -q 'jiang.syntax.associated().*jiang.syntax.projection_equal.*jiang.syntax.Element' "$work/assoc.syntax"
"$JIANGC" --dump-syntax -o "$work/path.syntax" "$generic/associated_type_qualified_impl.jiang"
grep -q 'jiang.syntax.path<#jiang.syntax.Left, #jiang.syntax.Element>' "$work/path.syntax"

# 单独验证所有权相关的语法保真度，语义检查与清理下降另行验证。
"$JIANGC" --dump-syntax -o "$work/owner.syntax" test/lang/ownership/run/box_ref_borrows_pointee.jiang
grep -q 'jiang.syntax.new(' "$work/owner.syntax"
grep -q '#jiang.syntax.owner<' "$work/owner.syntax"
"$JIANGC" --dump-syntax -o "$work/defer.syntax" test/lang/ownership/check/defer_scope_cleanup.jiang
grep -q 'jiang.syntax.defer() {' "$work/defer.syntax"
"$JIANGC" --dump-syntax -o "$work/drop.syntax" test/lang/ownership/run/ownership_field_move.jiang
grep -q 'jiang.syntax.intrinsic(.*#jiang.syntax.mut_ptr' "$work/drop.syntax"
grep -q 'jiang.syntax.function() #jiang.syntax.deinit' "$work/drop.syntax"

# 布局依赖触发两次重试，已经发布的回调不能重复生成。
# 重定位先于可写定义出现。按声明发射一次，不能因首次取址只读而改变存储权限。
"$JIANGC" --emit-llvm -o "$work/globals.ll" test/rebuild/run/direct_ir_global_identity.jiang
test "$(grep -c ' = internal global ' "$work/globals.ll")" -eq 1
grep -F ' = internal constant ptr getelementptr' "$work/globals.ll" >/dev/null
"$JIANGC" --dump-core --function main -o "$work/globals.core" test/rebuild/run/static_init.jiang
grep -F 'core.mem.address_of' "$work/globals.core" >/dev/null
# 异步取址经过泛型中转，验证正式入口能发射恢复函数，并且回调只交付一次。
async_source=test/rebuild/run/async_reachable.jiang
"$JIANGC" --dump-core -o "$work/async.core" "$async_source"
"$JIANGC" --dump-llvm -o "$work/async.target" "$async_source"
for dump in "$work/async.core" "$work/async.target"; do
  test "$(grep -c '^[^ ]*func() #core.func.signature<@run::@resume,' "$dump")" -eq 1
  test "$(grep -c '^[^ ]*func() #core.func.signature<@apply::.*::@resume,' "$dump")" -eq 1
done
"$JIANGC" --emit-llvm -o "$work/async.ll" "$async_source"
cat >> "$work/async.ll" <<'EOF'

@completed = internal global i32 0
@result = internal global {i1, [1 x i64]} zeroinitializer
@llvm.global_ctors = appending global [1 x {i32, ptr, ptr}] [{i32, ptr, ptr} {i32 65535, ptr @drive, ptr null}]
define internal {ptr,ptr} @check(ptr %ctx) {
 %flag = load i1, ptr @result
 br i1 %flag, label %ready, label %error
ready:
 %p = getelementptr {i1, [1 x i64]}, ptr @result, i32 0, i32 1
 %n = load i64, ptr %p
 %correct = icmp eq i64 %n, 42
 br i1 %correct, label %finish, label %error
finish:
 %old = load i32, ptr %ctx
 %next = add i32 %old, 1
 store i32 %next, ptr %ctx
 ret {ptr,ptr} zeroinitializer
error:
 call void @llvm.trap()
 unreachable
}
define internal void @drive() {
 %fn = call ptr @jiang_get_callback()
 %first = call {ptr,ptr} %fn({ptr,ptr,ptr} {ptr @result, ptr @completed, ptr @check}, i64 41)
 br label %loop
loop:
 %step = phi {ptr,ptr} [%first, %0], [%next, %run]
 %resume = extractvalue {ptr,ptr} %step, 1
 %stop = icmp eq ptr %resume, null
 br i1 %stop, label %done, label %run
run:
 %ctx = extractvalue {ptr,ptr} %step, 0
 %next = call {ptr,ptr} %resume(ptr %ctx)
 br label %loop
done:
 %n = load i32, ptr @completed
 %ok = icmp eq i32 %n, 1
 br i1 %ok, label %finish, label %error
finish:
 ret void
error:
 call void @llvm.trap()
 unreachable
}
EOF
sdk_args=()
while IFS= read -r arg; do
  if [ -n "$arg" ]; then sdk_args+=("$arg"); fi
done < <(jiang_macos_sdkroot_link_args)
for opt in 0 2; do
  "$LLVM_CLANG" ${sdk_args[@]+"${sdk_args[@]}"} -Wno-override-module -O"$opt" "$work/async.ll" -o "$work/async"
  rc=0
  "$work/async" || rc=$?
  test "$rc" = 42
done
# 同步根和两个直接任务共用启动协议，只有子任务需要异步等待记录。
for stage in core llvm; do
  for entry in main run; do
    dump="$work/task-$entry.$stage"
    "$JIANGC" --dump-"$stage" --function "$entry" -o "$dump" test/rebuild/run/task_start.jiang
    count=1
    if [ "$entry" = run ]; then
      count=2
      test "$(grep -c __jiang_structured_wait "$dump")" -eq 2
    fi
    test "$(grep -c __jiang_structured_prepare "$dump")" -eq "$count"
    test "$(grep -c __jiang_structured_launch "$dump")" -eq "$count"
    if grep -Eq 'jiang[.]coroutine[.](start|await|suspend)' "$dump"; then exit 1; fi
  done
done
# 继承域、取消检查点和清理等待都应在进入 Core 前完成转换。
for spec in release:coroutine_task cancelled:coroutine_task scoped:task_exit_order siblings:task_exit_order; do
  dump="$work/${spec%%:*}.core"
  "$JIANGC" --dump-core --function "${spec%%:*}" -o "$dump" "test/rebuild/check/${spec#*:}.jiang"
  grep -Fq __jiang_structured_wait "$dump"
  if grep -Eq 'jiang[.]coroutine[.](start|await|cancel|join|suspend|check_cancelled)' "$dump"; then exit 1; fi
done
grep -Fq __jiang_structured_active "$work/scoped.core"
grep -Fq __jiang_structured_cancel "$work/siblings.core"
# 无接收者的 Task 仍参加当前块的取消和等待。
"$JIANGC" --dump-core --function anonymous -o "$work/anonymous.core" test/rebuild/check/coroutine_task.jiang
for action in launch cancel wait; do
  grep -Fq "__jiang_structured_$action" "$work/anonymous.core"
done
if grep -Eq '__jiang_structured_(release|prepare_detached)|<task_drop[.]' "$work/anonymous.core"; then exit 1; fi
# 分离和堆任务都要生成独立存储和结果析构入口，拥有句柄释放不能变成等待。
for spec in detached:coroutine_task run:task_owner_consumption; do
  dump="$work/${spec%%:*}-heap.core"
  "$JIANGC" --dump-core --function "${spec%%:*}" -o "$dump" "test/rebuild/check/${spec#*:}.jiang"
  grep -Fq __jiang_structured_launch "$dump"
  grep -Fq '<task_drop.' "$dump"
  if grep -Eq 'jiang[.]coroutine[.](start|release_owner|cancel|await|join)' "$dump"; then exit 1; fi
done
grep -Fq __jiang_structured_release "$work/run-heap.core"
grep -Fq __jiang_structured_prepare_detached "$work/detached-heap.core"
if grep -Eq '__jiang_structured_(wait|cancel|join_blocking|release)' "$work/detached-heap.core"; then exit 1; fi
# 定向转储保留域常量的声明身份，包含回调签名但不展开无关正文。
for stage in core llvm; do
  # 两个串行域通过不同调用点并发进入同一个实例。转储也必须保留物理 ABI。
  "$JIANGC" --dump-"$stage" -o "$work/domains.$stage" test/rebuild/run/task_domains.jiang
  test "$(grep -c '^[^ ]*func() #core.func.signature<@rendezvous::@<instance[.][0-9]*>,' "$work/domains.$stage")" -eq 1
  test "$(grep -c '^    .*#core.func.signature<@rendezvous::@<instance[.][0-9]*>,' "$work/domains.$stage")" -eq 2
  test "$(grep -o '@rendezvous::@<instance[.][0-9]*>' "$work/domains.$stage" | sort -u | wc -l)" -eq 1
  "$JIANGC" --dump-"$stage" --function round_trip -o "$work/round.$stage" test/rebuild/run/task_domains.jiang
  test "$(grep -c __jiang_structured_launch "$work/round.$stage")" -eq 2
  test "$(grep -c __jiang_structured_wait "$work/round.$stage")" -eq 2
  # 只有异步域标注和函数指针调用时也要载入调度入口。
  "$JIANGC" --dump-"$stage" --function call_raw -o "$work/raw-domain.$stage" \
    test/lang/coroutine/check/domain_mutable_borrow_same_domain.jiang
  test "$(grep -c __jiang_structured_launch "$work/raw-domain.$stage")" -eq 1
  "$JIANGC" --dump-"$stage" --function exercise -o "$work/lane.$stage" test/rebuild/run/task_executor.jiang
  grep -Fq __jiang_structured_domain "$work/lane.$stage"
  grep -Fq __jiang_structured_end_domain "$work/lane.$stage"
  grep -Fq '<executor_enqueue.' "$work/lane.$stage"
  if grep -Eq 'jiang[.]coroutine[.](domain_ref|end_domain|suspend)' "$work/lane.$stage"; then exit 1; fi
  # 只有三次显式消费需要取走句柄，退出时遍历剩余元素不应再次取走。
  "$JIANGC" --dump-"$stage" --function exercise -o "$work/index.$stage" test/rebuild/run/task_index.jiang
  test "$(grep -c __jiang_structured_take_index "$work/index.$stage")" -eq 3
  "$JIANGC" --dump-"$stage" --function main -o "$work/generic.$stage" test/rebuild/run/task_generic_domain.jiang
  test "$(grep -c __jiang_structured_domain "$work/generic.$stage")" -eq 3
  # 外部异步直接调用和函数取址都经过注册与交权，避免把内部入口约定传给 C。
  "$JIANGC" --dump-"$stage" --function exercise -o "$work/external.$stage" test/rebuild/run/task_external.jiang
  test "$(grep -c __jiang_structured_external_begin "$work/external.$stage")" -eq 2
  test "$(grep -c __jiang_structured_external_park "$work/external.$stage")" -eq 2
  # 注册和交权都必须存在。立即恢复也须先认领再发布，不能留下未降级的内建调用。
  "$JIANGC" --dump-"$stage" --function read -o "$work/suspend.$stage" test/rebuild/check/coroutine_intrinsic_forward.jiang
  for action in begin park claim publish; do
    test "$(grep -c "__jiang_suspend_$action" "$work/suspend.$stage")" -eq 1
  done
  "$JIANGC" --dump-"$stage" --function wait_for_cancel -o "$work/handler.$stage" \
    test/rebuild/run/task_suspend_cancel.jiang
  test "$(grep -c __jiang_suspend_handler "$work/handler.$stage")" -eq 1
  # 形参只保留擦除后的回调，生成入口不能依赖字面量的定义位置。
  "$JIANGC" --dump-"$stage" --function install -o "$work/handler-param.$stage" test/rebuild/run/task_suspend_once.jiang
  test "$(grep -c __jiang_suspend_handler "$work/handler-param.$stage")" -eq 1
  "$JIANGC" --dump-"$stage" --function wait -o "$work/register-param.$stage" test/rebuild/run/task_suspend_once.jiang
  for action in begin park; do
    test "$(grep -c "__jiang_suspend_$action" "$work/register-param.$stage")" -eq 1
  done
done
# 退出时全部直接任务先收到取消，再逐个收尾，最后才可以析构共同作用域内的值。
"$JIANGC" --dump-sema --function pair -o "$work/children.sema" test/rebuild/check/task_exit_order.jiang
awk '
  / = jiang[.]coroutine[.]cancel[(]/ { if (joined || dropped) exit 1; cancelled++ }
  / = jiang[.]coroutine[.]join[(]/ { if (cancelled != 2 || dropped) exit 1; joined++ }
  /jiang[.]ownership[.]drop[(].*@Marker::@deinit/ { if (joined != 2) exit 1; dropped++ }
  END { if (cancelled != 2 || joined != 2 || dropped != 1) exit 1 }
' "$work/children.sema"
# 按后继边追踪每个出口。正常返回和取消都必须只析构一次，已等待的子任务不可再消费。
for entry in siblings scoped arguments; do
  "$JIANGC" --dump-sema --function "$entry" -o "$work/$entry.sema" test/rebuild/check/task_exit_order.jiang
  awk -v entry="$entry" '
    function trace(block,    path, steps) {
      while (block != "") {
        if (++steps > NR) exit 1
        path = path actions[block]
        block = cleanup[block]
      }
      return path
    }
    /jiang[.]sema[.]func[(]/ { active = index($0, "signature<@" entry ",") }
    !active { next }
    /^  \^bb/ { block = $1; sub(/[(].*/, "", block) }
    /coroutine[.]suspend[(]|coroutine[.]cancel_br[(]/ { normal[block] = $(NF-1); cancel[block] = $NF }
    /coroutine[.]suspend_cleanup[(]/ { cleanup[block] = $NF }
    /coroutine[.]cancel[(]/ { actions[block] = actions[block] "C" }
    /coroutine[.]join[(]/ { actions[block] = actions[block] "J" }
    /ownership[.]drop[(].*@Marker::@deinit/ { actions[block] = actions[block] "D" }
    /ownership[.]drop[(].*@Other::@deinit/ { actions[block] = actions[block] "O" }
    /coroutine[.]cancelled[(]/ { actions[block] = actions[block] "X" }
    /sema[.]return[(]/ { actions[block] = actions[block] "R" }
    END {
      # 入口取消时尚未初始化任何局部任务，正常边才进入原有的作用域。
      b = "^bb0"
      if (trace(cancel[b]) != "X") exit 1
      b = normal[b]
      if (entry == "scoped") {
        if (trace(normal[b]) != "CJDR" || trace(cancel[b]) != "CJDX") exit 1
      } else if (entry == "arguments") {
        if (trace(cancel[b]) != "CJX") exit 1
        b = normal[b]
        if (trace(cancel[b]) != "ODX" || trace(normal[b]) != "R") exit 1
      } else {
        if (trace(cancel[b]) != "CCJJDX") exit 1
        b = normal[b]
        if (trace(cancel[b]) != "CJDX") exit 1
        b = normal[b]
        if (trace(cancel[b]) != "DX" || trace(normal[b]) != "DR") exit 1
      }
    }
  ' "$work/$entry.sema"
done
# 析构保留在所有权方言，到 Core 后才成为调用。单独选择入口仍要解析隐式依赖。
"$JIANGC" --dump-sema -o "$work/drop.sema" test/rebuild/run/direct_ir_deinit_order.jiang
test "$(grep -c 'jiang.ownership.drop(' "$work/drop.sema")" -eq 6
"$JIANGC" --dump-core -o "$work/drop.core" test/rebuild/run/direct_ir_deinit_order.jiang
test "$(grep -c 'core.func.call(.*@deinit' "$work/drop.core")" -eq 6
if "$JIANGC" --function main --dump-core -o "$work/drop-failed.core" \
  test/rebuild/fail/direct_ir_deinit_comptime.jiang >"$work/drop.err" 2>&1; then exit 1; fi
grep -Fx comptime_assertion_failed "$work/drop.err" >/dev/null
# 分支移交后按存活标志覆盖，循环的 break、continue 和返回分别清理当前轮的绑定。
"$JIANGC" --dump-core -o "$work/box.core" test/rebuild/run/direct_ir_box_branch.jiang
test "$(grep -c 'core.mem.heap_free(' "$work/box.core")" -eq 3
"$JIANGC" --dump-core -o "$work/loop.core" test/rebuild/run/direct_ir_box_loop.jiang
test "$(grep -c 'core.mem.heap_free(' "$work/loop.core")" -eq 5
# 调用结果按值转交后由接收方清理。丢弃、自动读取及显式读取各自只清理一次。
"$JIANGC" --dump-core -o "$work/temporary.core" test/rebuild/run/direct_ir_box_temporary.jiang
test "$(grep -c 'core.mem.heap_free(' "$work/temporary.core")" -eq 5
# 重复读同一个字段不产生额外释放，未访问的兄弟字段仍需清理。
"$JIANGC" --dump-core -o "$work/fields.core" test/rebuild/run/direct_ir_box_fields.jiang
test "$(grep -c 'core.mem.heap_free(' "$work/fields.core")" -eq 2
if grep -F 'core.mem.take(' "$work/fields.core" >/dev/null; then exit 1; fi
# 只检查调用者也要加载实际省略的默认表达式，包含具体扩展新增的形参。
for test in direct_ir_default_projection direct_ir_default_added specialization_extension_default_alias; do
  if "$JIANGC" --function main --check "test/rebuild/fail/$test.jiang" >"$work/default.err" 2>&1; then exit 1; fi
  grep -Fx mutable_borrow_conflict "$work/default.err" >/dev/null
done
# 同一实例中的两个调用共享模板签名，只有裸字面量按具体扩展的形参重新定型。
"$JIANGC" --dump-core -o "$work/score.core" test/rebuild/run/specialization_extension_float.jiang
for width in 32 64; do
  grep -E "core.func.call.*@score.*array<.*>, 2>>.*!core.arith.f<$width>" "$work/score.core" >/dev/null
done
"$JIANGC" --dump-core -o "$work/retry.core" test/rebuild/run/direct_ir_nested_retry.jiang
test "$(grep -c 'core.func.func().*<lambda[.]' "$work/retry.core")" -eq 1

# 匿名函数必须从语法区域下降为独立函数，和普通函数共用取址操作。
for stage in syntax sema core llvm; do
    "$JIANGC" "--dump-$stage" -o "$work/lambda.$stage" test/rebuild/run/named_callback_lambda.jiang
done
grep -q 'jiang.syntax.lambda()' "$work/lambda.syntax"
grep -q 'jiang.sema.func().*<lambda[.]' "$work/lambda.sema"
grep -q 'core.func.address().*<lambda[.]' "$work/lambda.core"
grep -q 'llvm.func().*<lambda[.]' "$work/lambda.llvm"

# 被调值由语法 IR 的首个输入提供。编译期和运行期共用指针签名。
callback=test/rebuild/run/raw_fn_eval.jiang
for stage in syntax sema core llvm; do
    "$JIANGC" "--dump-$stage" -o "$work/callback.$stage" "$callback"
done
grep -q 'jiang.syntax.invoke_value(' "$work/callback.syntax"
grep -q 'jiang.sema.call_indirect(' "$work/callback.sema"
grep -q 'core.func.address(' "$work/callback.core"
grep -q 'core.func.call_indirect(' "$work/callback.core"
grep -q 'llvm.call_indirect(' "$work/callback.llvm"

# 改变无关类型的驻留顺序。两个函数中的同号断言各有独立位置，整份 LLVM 保持一致。
for padding in 'Int' 'Int[6][5]'; do
  cat > "$work/sites.jiang" <<EOF
alias Padding = $padding;
Int a(Int n) { assert(n > 0); n }
Int b(Int n) { assert(n > 0); n }
Int main() { a(20) + b(22) }
EOF
  "$JIANGC" --emit-llvm -o "$work/sites.$padding.ll" "$work/sites.jiang"
done
cmp "$work/sites.Int.ll" "$work/sites.Int[6][5].ll"
test "$(grep '^@\.jiang\.site\.' "$work/sites.Int.ll" | cut -d ' ' -f 1 | sort -u | wc -l)" -eq 2
grep -Fq 'sites.jiang:2:16' "$work/sites.Int.ll"
grep -Fq 'sites.jiang:3:16' "$work/sites.Int.ll"

# 求值和运行期共用泛型定义。只在求值时调用的函数和布尔实例都不应发射。
ct=test/rebuild/run/direct_ir_comptime.jiang
"$JIANGC" --dump-syntax -o "$work/ct.syntax" "$ct"
test "$(grep -c '#jiang.syntax.comptime' "$work/ct.syntax")" -eq 2
"$JIANGC" --dump-sema -o "$work/ct.sema" "$ct"
test "$(grep -c '^jiang.sema.comptime(' "$work/ct.sema")" -eq 2
"$JIANGC" --dump-core -o "$work/ct.core" "$ct"
test "$(grep -c '^core.func.initializer(' "$work/ct.core")" -eq 2
grep -Fq 'core.func.call' "$work/ct.core"
"$JIANGC" --emit-llvm -o "$work/ct.ll" "$ct"
test "$(grep -c '^define internal ' "$work/ct.ll")" -eq 2
grep -Eq '^define internal i64 .*[(]i64 ' "$work/ct.ll"
if "$JIANGC" --emit-llvm -o "$work/ct-fail.ll" test/rebuild/fail/direct_ir_comptime_assert.jiang 2>"$work/ct.err"; then
  exit 1
fi
grep -Fq 'direct_ir_comptime_assert.jiang:6:35' "$work/ct.err"
grep -Fq 'comptime_assertion_failed' "$work/ct.err"
test ! -e "$work/ct-fail.ll"

# 完整求值保留语义阶段的符号依赖，公共方言转储和发射只消费已物化的值。
# 选中函数的局部求值根按调用链加载依赖。求值完成后只发射 main 和折叠的返回值。
local_eval=test/rebuild/run/direct_ir_local_const_call.jiang
"$JIANGC" --check --function main "$local_eval"
"$JIANGC" --dump-core --function main -o "$work/local.core" "$local_eval"
grep -Fq 'bits(42)' "$work/local.core"
if grep -Eq 'constant_ref|core.func.call|initializer' "$work/local.core"; then exit 1; fi
"$JIANGC" --emit-llvm -o "$work/local.ll" "$local_eval"
test "$(grep -c '^define internal ' "$work/local.ll")" -eq 1

# 模板保留常量读取。三个具体实参只需三个求值结果，最终可执行文件只需两对运行期实例。
params=test/rebuild/run/direct_ir_const_param_regions.jiang
"$JIANGC" --dump-sema -o "$work/params.sema" "$params"
grep -Fq 'jiang.sema.const_read()' "$work/params.sema"
"$JIANGC" --dump-core -o "$work/params.core" "$params"
test "$(grep -c '^core.func.func.*@leaf::@<instance' "$work/params.core")" -eq 3
if grep -Eq 'constant_ref|const_read' "$work/params.core"; then exit 1; fi
"$JIANGC" --emit-llvm -o "$work/params.ll" "$params"
test "$(grep -c '^define internal i64 ' "$work/params.ll")" -eq 5
if "$JIANGC" --check --function main test/rebuild/fail/direct_ir_const_param_assert.jiang \
  2>"$work/params.err"; then exit 1; fi
grep -Fq 'comptime_assertion_failed' "$work/params.err"

# 同值的具名实参和字面量只保留一份直接调用目标。不同值使用不同的初值。
named=test/rebuild/run/direct_ir_const_param_identity.jiang
"$JIANGC" --dump-core -o "$work/named.core" "$named"
test "$(grep -c '^core.func.func.*@read::@<instance' "$work/named.core")" -eq 2
if grep -Eq 'constant_ref|const_read' "$work/named.core"; then exit 1; fi
"$JIANGC" --emit-llvm -o "$work/named.ll" "$named"
test "$(grep -c '^define internal i64 ' "$work/named.ll")" -eq 3
"$JIANGC" --check --function main test/rebuild/run/direct_ir_const_param_import.jiang

if "$JIANGC" --check --function main test/rebuild/fail/direct_ir_const_param_dependency.jiang \
  2>"$work/named.err"; then exit 1; fi
grep -Fq 'comptime_assertion_failed' "$work/named.err"

# 未绑定数组保留长度形参，运行时只消费特化后的具体存储和下标。
array=test/rebuild/run/const_param_array.jiang
"$JIANGC" --dump-sema -o "$work/array.sema" "$array"
grep -Fq '!jiang.sema.array<' "$work/array.sema"
grep -Fq 'jiang.sema.const_read()' "$work/array.sema"
"$JIANGC" --dump-core -o "$work/array.core" "$array"
grep -Fq '!core.aggregate.array<' "$work/array.core"
if grep -Eq 'jiang.sema.array|const_read|const_param' "$work/array.core"; then exit 1; fi

shape=test/rebuild/run/const_shape_relay.jiang
"$JIANGC" --dump-sema -o "$work/shape.sema" "$shape"
grep -Fq '!jiang.sema.array<!core.generic.type<@first::@T>' "$work/shape.sema"
grep -Fq '@first::@<const>.N' "$work/shape.sema"
grep -Fq 'jiang.place.index(' "$work/shape.sema"
"$JIANGC" --dump-core -o "$work/shape.core" "$shape"
test "$(grep -c '^core.func.func(.*@first::@<instance' "$work/shape.core")" -eq 1
if grep -Eq 'jiang.sema[.]|core[.]generic[.]' "$work/shape.core"; then exit 1; fi
"$JIANGC" --dump-core -o "$work/keys.core" test/rebuild/run/const_shape_identity.jiang
test "$(grep -c '^core.func.func(.*@score::@<instance' "$work/keys.core")" -eq 3

# 不同的静态地址不进入实例身份。逻辑长度和内嵌零仍参与比较。
"$JIANGC" --dump-core -o "$work/bytes.core" test/rebuild/run/direct_ir_bytes_identity.jiang
test "$(grep -c '^core.func.func(.*@size::@<instance' "$work/bytes.core")" -eq 3
"$JIANGC" --dump-core -o "$work/part.core" test/rebuild/run/direct_ir_bytes_projection.jiang
test "$(grep -c '^core.func.func(.*@read::@<instance' "$work/part.core")" -eq 1
if grep -Eq 'jiang.sema[.]|core[.]generic[.]' "$work/bytes.core" "$work/part.core"; then exit 1; fi

query=test/rebuild/run/direct_ir_type_layout.jiang
"$JIANGC" --dump-syntax -o "$work/query.syntax" "$query"
grep -Fq 'jiang.syntax.layout()' "$work/query.syntax"
"$JIANGC" --dump-sema -o "$work/query.sema" "$query"
grep -Fq 'core.generic.layout() #core.generic.size<!core.generic.type<' "$work/query.sema"
"$JIANGC" --dump-core -o "$work/query.core" "$query"
if grep -Eq 'core.generic.layout|jiang.syntax.layout|jiang.sema.array' "$work/query.core"; then exit 1; fi

layout=test/rebuild/run/direct_ir_layout_forward.jiang
"$JIANGC" --dump-signatures -o "$work/layout.sig" "$layout"
grep -Fq 'Int last(Int[count] a)' "$work/layout.sig"
if grep -Eq 'func\.|initializer' "$work/layout.sig"; then exit 1; fi
"$JIANGC" --dump-resolution -o "$work/layout.graph" "$layout"
grep -Fq '!core.aggregate.array<' "$work/layout.graph"
if grep -Fq 'jiang.sema.request(' "$work/layout.graph"; then exit 1; fi
"$JIANGC" --dump-core --function main -o "$work/layout.core" test/rebuild/run/direct_ir_layout_chain.jiang
grep -Fq '!core.aggregate.array<' "$work/layout.core"
if grep -Eq '@compute|@inner|@outer' "$work/layout.core"; then exit 1; fi
"$JIANGC" --dump-core --function main -o "$work/isolated.core" test/rebuild/fail/direct_ir_layout_unrelated.jiang
grep -Fq '@main' "$work/isolated.core"

# 无关的常量求值不能丢失被阻塞构造器的诊断位置。
recursive=test/rebuild/fail/direct_ir_layout_recursive_init.jiang
if "$JIANGC" --check "$recursive" >"$work/recursive.err" 2>&1; then exit 1; fi
grep -Fxq 'recursive_init_lifetime' "$work/recursive.err"
grep -Fq 'direct_ir_layout_recursive_init.jiang:9:23' "$work/recursive.err"
"$JIANGC" --check --function main "$recursive"

lexical=test/rebuild/run/direct_ir_lexical_layout_chain.jiang
"$JIANGC" --dump-sema -o "$work/lexical.sema" "$lexical"
# 三个局部初值和一个模块初值。两次布局请求不应重复发布区域。
test "$(grep -c '^jiang.sema.comptime()' "$work/lexical.sema")" -eq 4
"$JIANGC" --dump-core --function main -o "$work/lexical.core" "$lexical"
grep -Eq '!core.aggregate.array<.*>, 2>' "$work/lexical.core"
grep -Eq '!core.aggregate.array<.*>, 3>' "$work/lexical.core"
if grep -Eq '@helper|constant_ref|jiang.sema.comptime' "$work/lexical.core"; then exit 1; fi

fold=test/rebuild/run/direct_ir_const.jiang
"$JIANGC" --dump-sema -o "$work/fold.sema" "$fold"
grep -Fq 'core.func.constant_ref() #core.func.signature<@result,' "$work/fold.sema"
"$JIANGC" --dump-core -o "$work/fold.core" "$fold"
if grep -Fq 'constant_ref' "$work/fold.core"; then exit 1; fi
"$JIANGC" --emit-llvm -o "$work/fold.ll" "$fold"
test "$(grep -c '^define internal ' "$work/fold.ll")" -eq 1
grep -Fq '42' "$work/fold.ll"
"$JIANGC" --dump-llvm --function main -o "$work/fold.selected" "$fold"
test "$(grep -c '^llvm.func(' "$work/fold.selected")" -eq 1
grep -Fq 'bits(42)' "$work/fold.selected"
"$JIANGC" --check --function main test/rebuild/fail/direct_ir_const_unused.jiang
if "$JIANGC" --check --function main test/lang/constant/fail/recursive_global_const_function.jiang \
  2>"$work/fold.err"; then exit 1; fi
grep -Fq 'recursive_const_initializer' "$work/fold.err"

# 入口按模块角色引用确切声明。普通 main 和其他角色没有运行期可达边时不应发射。
# 两个区间共享同一份记录数组。未取址的常量和仅供求值的中间数据不生成全局存储。
projection=test/rebuild/run/direct_ir_const_relocation.jiang
"$JIANGC" --check --function read "$projection"
"$JIANGC" --emit-llvm -o "$work/relocation.ll" "$projection"
test "$(grep -c '^@\.jiang\.g[0-9].*internal constant' "$work/relocation.ll")" -eq 3
test "$(grep -c '^@\.jiang\.g[0-9].*internal constant .*ptr getelementptr' "$work/relocation.ll")" -eq 2

launch=test/lang/entry/run/main_overload.jiang
"$JIANGC" --dump-syntax -o "$work/entry.syntax" "$launch"
grep -Fq '#jiang.syntax.entry<#jiang.syntax.main>' "$work/entry.syntax"
"$JIANGC" --dump-resolution -o "$work/overload.entry" "$launch"
grep -Fq 'jiang.sema.entry() #jiang.sema.main<0, @<overload.' "$work/overload.entry"
roles=test/rebuild/run/direct_ir_entry_roles.jiang
"$JIANGC" --dump-resolution -o "$work/roles" "$roles"
grep -Fq 'jiang.sema.entry() #jiang.sema.main<0, @run>' "$work/roles"
grep -Fq 'jiang.sema.entry() #jiang.sema.syntax<0, @<types>::@Parser, #jiang.syntax."">' "$work/roles"
grep -Fq 'jiang.sema.entry() #jiang.sema.syntax<0, @<types>::@Parser, #jiang.syntax.parse>' "$work/roles"
grep -Fq 'jiang.sema.entry() #jiang.sema.dialect<0, @<types>::@D>' "$work/roles"
grep -Fq 'jiang.sema.entry() #jiang.sema.dialect<0, @<types>::@E>' "$work/roles"
"$JIANGC" --emit-llvm -o "$work/roles.ll" "$roles"
# 标准库也会发射内部函数。只检查程序入口和方言专用调用的可达性。
grep -Fq 'define i64 @__jiang_main()' "$work/roles.ll"
if grep -Fq 'dialect_only' "$work/roles.ll"; then exit 1; fi
"$JIANGC" --emit-llvm -o "$work/explicit.ll" test/rebuild/run/direct_ir_entry_last.jiang
if grep -Fq 'missing' "$work/explicit.ll"; then exit 1; fi
no_entry=test/rebuild/fixtures/modules/direct/no_local_entry.jiang
"$JIANGC" --dump-resolution -o "$work/imported.entry" "$no_entry"
grep -Fq 'jiang.sema.entry() #jiang.sema.main<1,' "$work/imported.entry"
if "$JIANGC" --emit-llvm "$no_entry" >"$work/entry.error" 2>&1; then exit 1; fi
grep -Fxq missing_main "$work/entry.error"

# 移位量按原宽度检查，除余和右移依据左值的符号性选择指令。
operations=test/rebuild/run/integer_ops.jiang
"$JIANGC" --dump-syntax -o "$work/ops.syntax" "$operations"
grep -Fq 'jiang.syntax.guard()' "$work/ops.syntax"
grep -Fq 'jiang.syntax.complement(' "$work/ops.syntax"
"$JIANGC" --emit-llvm -o "$work/ops.ll" "$operations"
for instruction in sdiv srem udiv urem ashr lshr; do
    grep -Fq "$instruction i8 " "$work/ops.ll"
done
grep -Fq 'icmp ult i16 ' "$work/ops.ll"

# 源类型决定扩展方向，入口 ABI 按实际返回类型归一化为 i32。
integer=test/rebuild/run/direct_ir_integer_extend.jiang
"$JIANGC" --dump-sema -o "$work/integer.sema" "$integer"
grep -Fq 'core.arith.intcast(' "$work/integer.sema"
"$JIANGC" --emit-llvm -o "$work/integer.ll" "$integer"
grep -Fq 'sext i8 ' "$work/integer.ll"
grep -Fq 'zext i8 ' "$work/integer.ll"
grep -Fq '%exit = zext i16 %result to i32' "$work/integer.ll"
"$JIANGC" --emit-llvm -o "$work/narrow.ll" test/rebuild/run/direct_ir_integer_narrow.jiang
grep -Fq 'trunc i' "$work/narrow.ll"
grep -Fq '%exit = sext i8 %result to i32' "$work/narrow.ll"

# 先确认字节数组按声明的位宽发射，再检查失败确实发生在切片绑定处。
"$JIANGC" --emit-llvm -o "$work/bytes.ll" test/rebuild/run/direct_ir_literal_bytes.jiang
grep -Fq '[2 x [2 x i8]]' "$work/bytes.ll"
grep -Fq 'icmp eq i8' "$work/bytes.ll"
if "$JIANGC" --check test/lang/type/fail/plain_array_to_sentinel_slice.jiang >"$work/sentinel" 2>&1; then
    exit 1
fi
grep -Fq 'plain_array_to_sentinel_slice.jiang:6:16' "$work/sentinel"
grep -Fxq initializer_type_mismatch "$work/sentinel"

"$JIANGC" --emit-llvm -o "$work/nominal.ll" test/rebuild/run/direct_ir_nominal_nested.jiang
grep -Fq 'define internal { { i64 } }' "$work/nominal.ll"
if grep -Fq 'core.generic' "$work/nominal.ll"; then exit 1; fi
if "$JIANGC" --function main --check test/rebuild/fail/direct_ir_nominal_escape.jiang >"$work/escape" 2>&1; then
    exit 1
fi
grep -Fxq borrowed_value_escape "$work/escape"

# 两个抽象接收者的关联项必须拥有各自的类型身份，防止嵌套实例合并。
"$JIANGC" --function sum --dump-sema -o "$work/items.sema" test/rebuild/run/assoc_unbound.jiang
for receiver in T U; do
  grep -F '@width::@' "$work/items.sema" | grep -Fq "@sum::@$receiver::@Source.Item"
done
# T 的第一层槽在声明时确定。两次 next 分别引入一层新的接收者，递归约束不能无限展开。
"$JIANGC" --dump-resolution -o "$work/chain.graph" test/rebuild/run/associated_recursive.jiang
test "$(grep -Fc 'jiang.sema.projection()' "$work/chain.graph")" -eq 2
grep -F 'jiang.sema.projection()' "$work/chain.graph" | grep -Fq '@read::@T::@Chain.Item'
"$JIANGC" --dump-resolution -o "$work/items.graph" test/rebuild/run/associated_const_projection.jiang
for owner in Left Right; do
  grep -F 'jiang.sema.associated()' "$work/items.graph" | grep -Fq "@$owner::@n, !core.arith."
done
"$JIANGC" --dump-resolution -o "$work/markers" test/rebuild/run/direct_ir_marker_alias.jiang
grep -Fq 'jiang.sema.trait() #jiang.sema.symbol<@api::@<types>::@Child>' "$work/markers"
grep -F 'jiang.sema.implements()' "$work/markers" | grep -Fq 'traits<@api::@<types>::@Child, @api::@<types>::@Root>'
"$JIANGC" --dump-resolution -o "$work/pattern" test/rebuild/run/direct_ir_marker_pattern.jiang
grep -Fq 'jiang.sema.implements() #jiang.sema.pattern<' "$work/pattern"

"$JIANGC" --dump-syntax -o "$work/chain" test/rebuild/run/direct_ir_receiver_once.jiang
test "$(grep -c 'jiang.syntax.invoke(.*) #jiang.syntax.make' "$work/chain")" -eq 1
grep -Fq 'jiang.syntax.invoke_member(' "$work/chain"
"$JIANGC" --dump-resolution -o "$work/factory" test/rebuild/run/trait_static.jiang
grep -F 'core.generic.declaration<' "$work/factory" | grep -Fq '@Factory::@make::@Self'

# 同一扩展可以使用记录方法、扩展方法或协议默认方法。重建后每项只保留一个选择。
"$JIANGC" --dump-resolution -o "$work/bindings.ir" test/rebuild/run/method_bindings.jiang
grep -F 'jiang.sema.method_binding()' "$work/bindings.ir" | grep -F '@Read::@' > "$work/read.methods"
test "$(wc -l < "$work/read.methods")" -eq 3
grep -F '@Read::@value,' "$work/read.methods" | grep -Fq '#jiang.sema.symbol<@<types>::@Box::@value>'
grep -F '@Read::@twice,' "$work/read.methods" | grep -Fq '#jiang.sema.symbol<@<types>::@Read::@twice>'
grep -F '@Read::@offset,' "$work/read.methods" | grep -Eq '#jiang.sema.symbol<@<types>::@<extend\.[0-9]+>::@offset>'

methods=test/rebuild/run/direct_ir_method_dispatch.jiang
"$JIANGC" --dump-sema -o "$work/methods.sema" "$methods"
grep -F 'jiang.sema.call(' "$work/methods.sema" | grep -F '@Value::@get' | grep -Fq '!core.generic.type<@read::@T>'
"$JIANGC" --emit-llvm -o "$work/methods.ll" "$methods"
test "$(grep -E 'call i64 @[^ (]+\(ptr ' "$work/methods.ll" | cut -d@ -f2 | cut -d'(' -f1 | sort -u | wc -l)" -eq 2
if grep -Fq 'core.generic' "$work/methods.ll"; then exit 1; fi

# 普通目标胜出时不生成另一个泛型实例。显式绑定与推导绑定共享同一函数。
overloaded=test/rebuild/run/overload_demand.jiang
"$JIANGC" --emit-llvm -o "$work/overload.ll" "$overloaded"
test "$(grep -c '^define internal ' "$work/overload.ll")" -eq 3
test "$(grep -c 'call i64 @.*(i1 ' "$work/overload.ll")" -eq 2
test "$(grep 'call i64 @.*(i1 ' "$work/overload.ll" | cut -d@ -f2 | cut -d'(' -f1 | sort -u | wc -l)" -eq 1
"$JIANGC" --function main --check test/rebuild/run/overload_module.jiang

# 默认表达式保留声明上下文。仅为省略的实参生成调用，显式传参不能带入不可达的外部符号。
"$JIANGC" --dump-syntax -o "$work/default.syntax" test/rebuild/run/direct_ir_default_generic.jiang
grep -Fq 'jiang.syntax.default_expr' "$work/default.syntax"
"$JIANGC" --function main --dump-sema -o "$work/default.sema" test/rebuild/run/direct_ir_default_module.jiang
test "$(grep -F 'jiang.sema.call()' "$work/default.sema" | grep -Fc '@dep::@<default.')" -eq 3
"$JIANGC" --emit-llvm -o "$work/default.ll" test/rebuild/run/direct_ir_default_omit.jiang
if grep -Fq 'no_such_default' "$work/default.ll"; then exit 1; fi
test "$(grep -c '^define internal ' "$work/default.ll")" -eq 2

# 实例检查独立于实际的默认调用，定向检查也应包含默认表达式的编译期断言。
for test in specialization_defaults_unused specialization_default_regions direct_ir_default_check_nested; do
  if "$JIANGC" --function main --check "test/rebuild/fail/$test.jiang" >"$work/check.err" 2>&1; then exit 1; fi
  grep -Fxq comptime_assertion_failed "$work/check.err"
done
"$JIANGC" --dump-core -o "$work/explicit.core" test/rebuild/run/direct_ir_default_check_explicit.jiang
if grep -Fq '@<default.' "$work/explicit.core"; then exit 1; fi
"$JIANGC" --dump-core -o "$work/mixed.core" test/rebuild/run/direct_ir_default_check_mixed.jiang
test "$(grep -c 'core.func.call().*@<default[.]' "$work/mixed.core")" -eq 1
test "$(grep -c 'core.func.func().*@<default[.]' "$work/mixed.core")" -eq 1

# 省略的私有字段使用所属记录的默认表达式，显式提供的字段不发射默认调用。
"$JIANGC" --function main --dump-sema -o "$work/field.sema" test/rebuild/run/direct_ir_field_module.jiang
grep -F 'jiang.sema.call()' "$work/field.sema" | grep -Fq '@dep::@<types>::@Options::@<default.'
"$JIANGC" --emit-llvm -o "$work/field.ll" test/rebuild/run/direct_ir_field_default.jiang
if grep -Fq 'never_called' "$work/field.ll"; then exit 1; fi

# 断言走公共分支和失败出口。只发射可达代码使用的静态字节串，消息不参与格式解析。
assertions=test/rebuild/run/direct_ir_assert_bytes.jiang
"$JIANGC" --dump-syntax -o "$work/assert.syntax" "$assertions"
grep -Fq '"unreachable-message\0Aend"' "$work/assert.syntax"
"$JIANGC" --dump-sema -o "$work/mut.sema" test/rebuild/check/direct_ir_assert_mut.jiang
grep -Fq 'reborrow' "$work/mut.sema"
"$JIANGC" --dump-core -o "$work/assert.core" test/lang/runtime/run/std_assert_message.jiang
grep -Fq 'core.cf.cond_br(' "$work/assert.core"
grep -Fq 'core.func.trap(' "$work/assert.core"
"$JIANGC" --emit-llvm -o "$work/assert.ll" "$assertions"
test "$(grep -c '^@\.jiang\.g[0-9].*private unnamed_addr constant' "$work/assert.ll")" -eq 1
test "$(grep -Fc 'define internal void @.jiang.report(' "$work/assert.ll")" -eq 1
if grep -Fq 'unreachable-message' "$work/assert.ll"; then exit 1; fi
"$JIANGC" --emit-llvm -o "$work/shadow.ll" test/rebuild/run/assertion_shadow.jiang
if grep -Fq '@.jiang.report' "$work/shadow.ll"; then exit 1; fi

# 固定地址对象的目标直接传给构造器，禁止从额外的临时记录按值拷贝。
pinned=test/rebuild/run/direct_ir_init_pin.jiang
"$JIANGC" --dump-sema -o "$work/pinned.sema" "$pinned"
test "$(grep -Fc 'jiang.sema.init(' "$work/pinned.sema")" -eq 2
"$JIANGC" --emit-llvm -o "$work/pinned.ll" "$pinned"
test "$(grep -Fc 'alloca { i64 }' "$work/pinned.ll")" -eq 2
test "$(grep -c 'call void .*[(]ptr ' "$work/pinned.ll")" -eq 2
if grep -Fq 'store { i64 }' "$work/pinned.ll"; then exit 1; fi

# 单函数检查也必须沿依赖找到构造器正文，按字段传播来源。
"$JIANGC" --function make --check test/rebuild/run/direct_ir_init_forward.jiang
if "$JIANGC" --function bad --check test/rebuild/fail/initlife_caller.jiang >"$work/init.log" 2>&1; then exit 1; fi
grep -Fxq 'borrowed_value_escape' "$work/init.log"

# 默认方法仅检查一次。发射时绑定实际实现，未使用的默认体不引入外部依赖。
fallback=test/rebuild/run/direct_ir_tdefault_override.jiang
"$JIANGC" --dump-sema -o "$work/fallback.sema" "$fallback"
grep -F '@Read::@value::@<instance.' "$work/fallback.sema" | grep -Fq '@Read::@twice::@Self'
"$JIANGC" --emit-llvm -o "$work/fallback.ll" "$fallback"
test "$(grep -c '^define internal ' "$work/fallback.ll")" -eq 4
if grep -Eq 'unavailable|core.generic' "$work/fallback.ll"; then exit 1; fi
"$JIANGC" --function main --check test/rebuild/run/direct_ir_tdefault_forward.jiang

# 扩展独立注册。扩展参数和方法自己的参数共同确定实例。
extension=test/rebuild/run/extension_generic.jiang
"$JIANGC" --dump-syntax -o "$work/extension.syntax" "$extension"
grep -Fq 'jiang.syntax.extend()' "$work/extension.syntax"
"$JIANGC" --dump-resolution -o "$work/extension.ir" "$extension"
grep -F '@<extend.' "$work/extension.ir" | grep -F '@pick::@T' | grep -Fq '@pick::@U'
"$JIANGC" --emit-llvm -o "$work/extension.ll" "$extension"
test "$(grep -c '^define internal ' "$work/extension.ll")" -eq 2
test "$(grep -c 'call i64 @.*(ptr ' "$work/extension.ll")" -eq 2
"$JIANGC" --function main --check test/rebuild/run/direct_ir_extend_reexport.jiang

generic_method=test/rebuild/run/direct_ir_gmethod_apply.jiang
"$JIANGC" --dump-resolution -o "$work/gmethod.ir" "$generic_method"
grep -Fq 'core.generic.declaration<@<types>::@Box::@pick, @<types>::@Box::@pick::@T, @<types>::@Box::@pick::@U>' \
    "$work/gmethod.ir"
"$JIANGC" --emit-llvm -o "$work/gmethod.ll" "$generic_method"
test "$(grep -c '^define internal ' "$work/gmethod.ll")" -eq 3
test "$(grep -c 'call i64 @.*(ptr ' "$work/gmethod.ll")" -eq 2
test "$(grep 'call i64 @.*(ptr ' "$work/gmethod.ll" | cut -d@ -f2 | cut -d'(' -f1 | sort -u | wc -l)" -eq 1
if grep -Fq 'core.generic' "$work/gmethod.ll"; then exit 1; fi

generic=test/rebuild/run/direct_ir_generic.jiang
"$JIANGC" --dump-resolution -o "$work/generic.graph" "$generic"
grep -Fq 'core.generic.declaration<@relay, @relay::@T>' "$work/generic.graph"
"$JIANGC" --function relay --dump-sema -o "$work/generic.sema" "$generic"
grep -Fq 'core.generic.type<@relay::@T>' "$work/generic.sema"
grep -Fq 'jiang.ownership.move(' "$work/generic.sema"
"$JIANGC" --emit-llvm -o "$work/generic.ll" "$generic"
test "$(grep -c '^define internal i64 ' "$work/generic.ll")" -eq 3
test "$(grep -c '^define internal i1 ' "$work/generic.ll")" -eq 2
if grep -Fq 'core.generic' "$work/generic.ll"; then exit 1; fi
"$JIANGC" --function main --check test/rebuild/fail/direct_ir_generic_return.jiang
"$JIANGC" --function main --check test/rebuild/run/direct_ir_generic_array_slots.jiang
for name in mut_ref slice_mut array_element array_nested; do
    file="test/rebuild/fail/direct_ir_generic_$name.jiang"
    if "$JIANGC" --function main --check "$file" >"$work/caller" 2>&1; then exit 1; fi
    grep -Fxq "$(sed -n '1s|^// expected: ||p' "$file")" "$work/caller"
done

"$JIANGC" --dump-syntax -o "$work/meet.syntax" test/rebuild/run/direct_ir_life_meet.jiang
grep -Fq 'jiang.syntax.life_meet' "$work/meet.syntax"
grep -Fq 'jiang.syntax.life_product' "$work/meet.syntax"
"$JIANGC" --dump-sema -o "$work/meet.sema" test/rebuild/check/direct_ir_life_meet.jiang
test "$(grep -Fo 'jiang.sema.flow<' "$work/meet.sema" | wc -l)" -eq 2
if "$JIANGC" --function main --check test/rebuild/fail/direct_ir_life_meet.jiang >"$work/meet" 2>&1; then
    exit 1
fi
grep -Fxq borrowed_value_escape "$work/meet"
"$JIANGC" --function copy_pair --check test/lang/lifetime/check/reference_public_region_projection.jiang

for source in bound_field_extern_x.jiang bound_field_extern_y.jiang bound_field_package; do
    if "$JIANGC" --function exercise --check "test/rebuild/fail/$source" >"$work/extern" 2>&1; then exit 1; fi
    grep -Fxq mutable_borrow_conflict "$work/extern"
done
# 跨模块的外部声明共享链接名，调用权限仍保留在各自的函数签名上。
"$JIANGC" --dump-resolution -o "$work/extern.ir" test/rebuild/run/direct_ir_extern.jiang
test "$(grep -Fc 'jiang.sema.external() #builtin.labs ' "$work/extern.ir")" = 1
test "$(grep -Fc 'jiang.sema.linkage()' "$work/extern.ir")" = 1
"$JIANGC" --emit-llvm -o "$work/extern.ll" test/rebuild/run/direct_ir_extern.jiang
test "$(grep -Fc 'declare i64 @"labs"(i64)' "$work/extern.ll")" = 1
if grep -Fq unreachable_symbol "$work/extern.ll"; then exit 1; fi
for stage in sema core llvm; do
    "$JIANGC" "--dump-$stage" -o "$work/prototype.$stage" test/rebuild/check/direct_ir_prototype.jiang
    grep -Fq '#core.func.declaration' "$work/prototype.$stage"
done
if "$JIANGC" --emit-llvm -o "$work/prototype.ll" test/rebuild/check/direct_ir_prototype.jiang 2>"$work/proto"; then
    exit 1
fi
grep -Fxq missing_definition "$work/proto"

record=test/rebuild/run/direct_ir_record_write.jiang
"$JIANGC" --dump-syntax -o "$work/record.syntax" "$record"
grep -Fq 'jiang.syntax.record(' "$work/record.syntax"
grep -Fq 'jiang.syntax.member(' "$work/record.syntax"
"$JIANGC" --dump-sema -o "$work/record.sema" "$record"
grep -Fq 'jiang.place.field(' "$work/record.sema"
"$JIANGC" --dump-core -o "$work/record.core" "$record"
grep -Fq 'core.mem.field(' "$work/record.core"
"$JIANGC" --function main --check test/rebuild/fail/direct_ir_record_foreign.jiang
"$JIANGC" --function main --dump-resolution -o "$work/point" test/rebuild/run/direct_ir_record_import.jiang
test "$(grep -c 'jiang.sema.record_layout<' "$work/point")" = 1
if grep -Fq 'Secret' "$work/point"; then exit 1; fi

tuple=test/rebuild/run/direct_ir_tuple.jiang
"$JIANGC" --dump-syntax -o "$work/tuple.syntax" "$tuple"
grep -Fq 'jiang.syntax.tuple(' "$work/tuple.syntax"
grep -Fq 'jiang.syntax.subscript(' "$work/tuple.syntax"
"$JIANGC" --dump-core -o "$work/tuple.core" "$tuple"
grep -Fq 'core.aggregate.pack(' "$work/tuple.core"
grep -Fq 'core.aggregate.extract(' "$work/tuple.core"
"$JIANGC" --emit-llvm -o "$work/unary.ll" test/rebuild/run/direct_ir_tuple_unary.jiang
if grep -Eq 'insertvalue|extractvalue' "$work/unary.ll"; then exit 1; fi
"$JIANGC" --dump-resolution -o "$work/pairs" test/rebuild/run/direct_ir_tuple_alias.jiang
test "$(grep -c 'jiang.sema.alias_bound(' "$work/pairs")" = 4

app=test/rebuild/run/direct_ir_packages
"$JIANGC" --emit-llvm -o "$work/packages.ll" "$app"
test "$(grep -c '^define internal ' "$work/packages.ll")" = 4
"$JIANGC" --function main --check "$app"
if "$JIANGC" --function read --check "$app" 2>"$work/selection.err"; then exit 1; fi
grep -Fq 'unknown_function' "$work/selection.err"
grep -Fq 'direct_ir_packages/main.jiang:' "$work/selection.err"

sample=test/rebuild/run/direct_ir_forward.jiang
for stage in syntax sema core llvm; do
  "$JIANGC" "--dump-$stage" -o "$work/$stage" "$sample"
done
grep -Fq 'jiang.syntax.invoke' "$work/syntax"
grep -Fq 'jiang.syntax.bind' "$work/syntax"
grep -Fq 'jiang.sema.call' "$work/sema"
grep -Fq 'core.arith.muli' "$work/core"
grep -Fq 'llvm.call' "$work/llvm"
if grep -F 'jiang.syntax.' "$work/sema" || grep -F 'jiang.' "$work/core"; then exit 1; fi
"$JIANGC" --emit-llvm -o "$work/out.ll" "$sample"
grep -Fq 'define i32 @main()' "$work/out.ll"
"$JIANGC" --function main --check test/rebuild/fail/direct_ir_unresolved.jiang
if "$JIANGC" --emit-llvm -o "$work/fail.ll" test/rebuild/fail/direct_ir_unresolved.jiang 2>"$work/err"; then
  exit 1
fi
test ! -e "$work/fail.ll"
grep -Fq 'direct_ir_unresolved.jiang:4:16' "$work/err"
grep -Fq 'unknown_name' "$work/err"
args=test/rebuild/run/direct_ir_arguments.jiang
"$JIANGC" --dump-signatures -o "$work/signatures" "$args"
grep -Fxq 'Int combine(Int x, Int y, Int z, Int w, Int v)' "$work/signatures"
"$JIANGC" --dump-signatures -o "$work/access.sig" test/rebuild/fail/direct_ir_access_after_signature.jiang
grep -Fxq 'Int& pick(Bool flag, Int& x, Int& y)' "$work/access.sig"
"$JIANGC" --function main --dump-syntax -o "$work/calls" "$args"
grep -Fq 'jiang.syntax.invoke(%0, %1)' "$work/calls"
"$JIANGC" --function main --dump-core -o "$work/call-core" "$args"
grep -Fq 'core.func.call(' "$work/call-core"
if grep -Fq 'jiang.' "$work/call-core"; then exit 1; fi
if "$JIANGC" --function main --check test/rebuild/fail/direct_ir_parameter_duplicate.jiang 2>"$work/dup"; then
  exit 1
fi
grep -Fq 'direct_ir_parameter_duplicate.jiang:3:24' "$work/dup"
grep -Fq 'duplicate_def' "$work/dup"
# 签名绑定按需发生，重复请求共享同一个已完成操作。
demand=test/rebuild/fail/direct_ir_alias_missing.jiang
"$JIANGC" --dump-resolution --function main -o "$work/partial" "$demand"
test "$(grep -c 'jiang.sema.declared(' "$work/partial")" = 2
grep -Fq '@twice,' "$work/partial"
if grep -Fq '@invalid,' "$work/partial"; then exit 1; fi
if "$JIANGC" --function twice --check "$demand" 2>"$work/missing"; then exit 1; fi
grep -Fq 'direct_ir_alias_missing.jiang:5:13' "$work/missing"
grep -Fq 'unresolved_type' "$work/missing"
"$JIANGC" --function main --check test/rebuild/fail/direct_ir_alias_cycle.jiang
# 从声明图恢复泛型声明与 Trait 需求。默认实参的辅助函数无需实现，真正缺失的方法仍应报错。
"$JIANGC" --dump-resolution -o "$work/headers" test/rebuild/run/direct_ir_tdefault_args.jiang
grep -Fq '#core.generic.declaration<@read, @read::@T>' "$work/headers"
grep -Fq '#core.func.signature<@<types>::@Read::@answer,' "$work/headers"
if "$JIANGC" --dump-resolution -o "$work/absent" test/rebuild/fail/conformance_missing.jiang 2>"$work/required"; then
  exit 1
fi
grep -Fxq 'missing_trait_method_impl' "$work/required"
places=test/rebuild/run/direct_ir_places.jiang
"$JIANGC" --dump-resolution -o "$work/aliases" "$places"
test "$(grep -c 'jiang.sema.alias_bound(' "$work/aliases")" = 2
"$JIANGC" --dump-signatures -o "$work/bindings" "$places"
grep -Fxq 'Count step(Count n!)' "$work/bindings"
"$JIANGC" --dump-sema -o "$work/places" "$places"
for op in place.local place.parameter place.uninit place.store ownership.copy; do
  grep -Fq "jiang.$op(" "$work/places"
done
"$JIANGC" --dump-core -o "$work/storage" "$places"
for op in alloc_init alloc store load; do grep -Fq "core.mem.$op(" "$work/storage"; done
if grep -Eq 'jiang\.(place\.(local|store)|ownership\.copy)\(' "$work/storage"; then exit 1; fi
# 转储覆盖用户请求的定义，发射只从运行期根遍历。
diamond=test/rebuild/run/direct_ir_reachable.jiang
"$JIANGC" --dump-core -o "$work/all.core" "$diamond"
grep -Fq '@unused' "$work/all.core"
"$JIANGC" --emit-llvm -o "$work/live.ll" "$diamond"
test "$(grep -c '^define internal ' "$work/live.ll")" = 4
if grep -Fq '987654' "$work/live.ll"; then exit 1; fi
# 同一声明图在常规检查和完整恢复后都应沿公开路径检查重载，私有导入不扩大接口。
surface="$work/package_surface"
mkdir -p "$surface"
echo '#package { name = "surface"; root = "main.jiang"; }' > "$surface/package.jiang"
cat > "$surface/lib.jiang" <<'END'
struct Hidden {}
Void reveal(Int n) {}
public Void reveal(Hidden value) {}
END
for mode in --check --dump-resolution; do
  echo 'alias lib = import "lib.jiang";' > "$surface/main.jiang"
  "$JIANGC" "$mode" "$surface" > /dev/null
  for edge in 'public alias lib = import "lib.jiang";' 'public alias * = import "lib.jiang";' \
      'alias lib = import "lib.jiang"; public alias api = lib;'; do
    echo "$edge" > "$surface/main.jiang"
    if "$JIANGC" "$mode" "$surface" > /dev/null 2>"$work/surface.err"; then exit 1; fi
    grep -Fxq public_api_unexported_type "$work/surface.err"
    grep -Fq 'lib.jiang:3:' "$work/surface.err"
  done
done

# 前向调用让第二个非法签名先发布，首条诊断仍须指向源码靠前的声明。
cat > "$surface/main.jiang" <<'END'
struct Hidden {}
Void caller(Hidden x) { leak2(x); }
public Void leak(Hidden x) {}
public Void leak2(Hidden y) {}
Int main() { 0 }
END
for mode in --check --dump-resolution --emit-llvm; do
  if "$JIANGC" "$mode" "$surface" > /dev/null 2>"$work/surface.err"; then exit 1; fi
  grep -Fxq public_api_unexported_type "$work/surface.err"
  grep -Fq 'main.jiang:3:13' "$work/surface.err"
done

wildcard=test/rebuild/run/direct_ir_wildcard.jiang
"$JIANGC" --dump-resolution -o "$work/wildcard" "$wildcard"
test "$(grep -c 'jiang.sema.declared(' "$work/wildcard")" = 3
if grep -Fq 'jiang.sema.alias_path(' "$work/wildcard"; then exit 1; fi
"$JIANGC" --emit-llvm -o "$work/wildcard.ll" "$wildcard"
test "$(grep -c '^define internal ' "$work/wildcard.ll")" = 3
modules=test/rebuild/run/direct_ir_modules.jiang
"$JIANGC" --function main --dump-resolution -o "$work/modules" "$modules"
for namespace in numbers flags; do
  test "$(grep -Fc "jiang.sema.namespace() #builtin.$namespace {" "$work/modules")" = 1
  grep -F -A2 "jiang.sema.namespace() #builtin.$namespace {" "$work/modules" |
    grep -Fq "#builtin.value> #core.func.signature<@$namespace::@value,"
done
grep -Fq '@numbers::@value' "$work/modules"
grep -Fq '@flags::@value' "$work/modules"
test "$(grep -c 'jiang.sema.declared(' "$work/modules")" = 4
"$JIANGC" --dump-signatures -o "$work/module-signatures" "$modules"
grep -Fxq 'Local add(numbers.Result n)' "$work/module-signatures"
test "$(grep -c 'Int hidden()' "$work/module-signatures")" = 1
deferred=test/rebuild/fail/direct_ir_module_demand.jiang
"$JIANGC" --function main --check "$deferred"
if "$JIANGC" --check "$deferred" 2>"$work/module-error"; then exit 1; fi
grep -Fq 'fixtures/modules/direct/invalid.jiang:5:1' "$work/module-error"
mkdir -p "$work/inputs"
printf '%s\n' 'alias lib = import "lib.jiang";' 'Int main() { lib.answer() }' >"$work/inputs/main.jiang"
printf '%s\n' '/// 文档内容。' 'public Int answer() { 42 }' >"$work/inputs/lib.jiang"
cp "$work/inputs/lib.jiang" "$work/original"
if "$JIANGC" --dump-core -o "$work/inputs/lib.jiang" "$work/inputs/main.jiang" 2>"$work/conflict"; then exit 1; fi
grep -Fq 'input and output paths must differ' "$work/conflict"
cmp "$work/original" "$work/inputs/lib.jiang"
# 只检查调用方，返回来源应完全由签名决定。
"$JIANGC" --function main --check test/rebuild/run/direct_ir_loan_source.jiang
if "$JIANGC" --function main --check test/rebuild/fail/direct_ir_loan_source.jiang >"$work/loan" 2>&1; then
    exit 1
fi
grep -Fq 'mutable_borrow_conflict' "$work/loan"
"$JIANGC" --function main --check test/rebuild/run/direct_ir_region_write.jiang
if "$JIANGC" --function main --check test/rebuild/fail/direct_ir_region_order.jiang >"$work/order" 2>&1; then
    exit 1
fi
grep -Fq 'lifetime_constraint_not_satisfied' "$work/order"
for name in write_x write_y linked project cycle; do
    file="test/rebuild/fail/direct_ir_region_${name}.jiang"
    if "$JIANGC" --function main --check "$file" >"$work/region" 2>&1; then exit 1; fi
    grep -Fq 'mutable_borrow_conflict' "$work/region"
done
# 只请求另一个包的签名。调用前的旧数组和签名允许写入的新数组都不能被提前改写。
"$JIANGC" --function main --check test/rebuild/run/direct_ir_slice_package
if "$JIANGC" --function main --check test/rebuild/fail/direct_ir_slice_package >"$work/slice" 2>&1; then exit 1; fi
grep -Fq 'mutable_borrow_conflict' "$work/slice"
if "$JIANGC" --function exercise --check test/rebuild/fail/bound_field_direct.jiang >"$work/array" 2>&1; then
    exit 1
fi
grep -Fq 'mutable_borrow_conflict' "$work/array"
"$JIANGC" --dump-sema -o "$work/view.sema" test/rebuild/run/direct_ir_slice_ranges.jiang
grep -Fq 'jiang.ownership.reborrow_slice(' "$work/view.sema"
grep -Fq 'jiang.ownership.slice_index(' "$work/view.sema"
grep -Fq 'core.cf.cond_br(' "$work/view.sema"
logic=test/rebuild/run/direct_ir_short_circuit.jiang
"$JIANGC" --dump-syntax -o "$work/logic.syntax" "$logic"
grep -Fq 'jiang.syntax.and(' "$work/logic.syntax"
grep -Fq 'jiang.syntax.or(' "$work/logic.syntax"
"$JIANGC" --emit-llvm -o "$work/logic.ll" "$logic"
grep -Fq 'phi i1' "$work/logic.ll"
grep -Fq 'br i1' "$work/logic.ll"
# 泛型的同一条分支在两个实例中具有不同的块参数类型。固定地址的构造不得复制聚合。
"$JIANGC" --emit-llvm -o "$work/join.ll" test/rebuild/run/direct_ir_join_generic.jiang
grep -Fq 'phi i1 ' "$work/join.ll"
grep -Fq 'phi i64 ' "$work/join.ll"
"$JIANGC" --emit-llvm -o "$work/join-pin.ll" test/rebuild/run/direct_ir_join_pin.jiang
test "$(grep -Fc 'alloca { i64 }' "$work/join-pin.ll")" -eq 1
test "$(grep -c 'call void .*[(]ptr ' "$work/join-pin.ll")" -eq 2
if grep -Fq 'store { i64 }' "$work/join-pin.ll"; then exit 1; fi
enumeration=test/rebuild/run/direct_ir_enum_generic.jiang
"$JIANGC" --dump-syntax -o "$work/enum.syntax" "$enumeration"
grep -Fq 'jiang.syntax.enum(' "$work/enum.syntax"
grep -Fq 'jiang.syntax.variant(' "$work/enum.syntax"
"$JIANGC" --dump-resolution -o "$work/enum.resolution" "$enumeration"
test "$(grep -c 'jiang.sema.enum_layout<' "$work/enum.resolution")" = 1
grep -Fq 'core.aggregate.tag<#core.aggregate.applied<' "$work/enum.resolution"
"$JIANGC" --dump-core -o "$work/enum.core" "$enumeration"
grep -Fq 'core.aggregate.inject(' "$work/enum.core"
grep -Fq 'core.mem.load_tag(' "$work/enum.core"
grep -Fq 'core.mem.payload_address(' "$work/enum.core"
"$JIANGC" --emit-llvm -o "$work/enum.ll" "$enumeration"
if grep -Fq 'core.generic' "$work/enum.ll"; then exit 1; fi
test "$(grep -Ec '^define internal i[0-9]+ .*\(\{ i32,' "$work/enum.ll")" = 2

selection=test/rebuild/run/direct_ir_match_switch.jiang
"$JIANGC" --dump-syntax -o "$work/selection.syntax" "$selection"
grep -Fq 'jiang.syntax.switch(' "$work/selection.syntax"
grep -Fq 'jiang.syntax.arm(' "$work/selection.syntax"
"$JIANGC" --dump-core -o "$work/selection.core" "$selection"
grep -Fq 'core.aggregate.payload(' "$work/selection.core"
grep -Fq 'core.cf.cond_br(' "$work/selection.core"
if grep -Fq 'jiang.syntax.' "$work/selection.core"; then exit 1; fi

optional=test/rebuild/run/direct_ir_optional_match.jiang
"$JIANGC" --dump-syntax -o "$work/optional.syntax" "$optional"
grep -Fq 'jiang.syntax.is_case(' "$work/optional.syntax"
"$JIANGC" --dump-sema -o "$work/optional.sema" "$optional"
"$JIANGC" --dump-core -o "$work/optional.core" "$optional"
for operation in inject discriminant payload; do
    grep -Fq "jiang.sema.$operation(" "$work/optional.sema"
    grep -Fq "core.aggregate.$operation(" "$work/optional.core"
done

"$JIANGC" --check --function read test/rebuild/run/direct_ir_receiver_forward.jiang
iteration=test/rebuild/run/direct_ir_for_array.jiang
"$JIANGC" --dump-syntax -o "$work/iteration.syntax" "$iteration"
grep -Fq 'jiang.syntax.for_in(' "$work/iteration.syntax"
grep -Fq 'jiang.syntax.for_range(' "$work/iteration.syntax"
"$JIANGC" --emit-llvm -o "$work/iteration.ll" "$iteration"
grep -Fq 'phi i64' "$work/iteration.ll"

flow=test/rebuild/run/direct_ir_nested_loop.jiang
"$JIANGC" --dump-syntax -o "$work/flow.syntax" "$flow"
grep -Fq 'jiang.syntax.while()' "$work/flow.syntax"
grep -Fq 'jiang.syntax.if()' "$work/flow.syntax"
grep -Fq 'jiang.syntax.break()' "$work/flow.syntax"
grep -Fq 'jiang.syntax.continue()' "$work/flow.syntax"
"$JIANGC" --dump-sema -o "$work/flow.sema" "$flow"
grep -Fq 'core.cf.cond_br(' "$work/flow.sema"
grep -Fq 'core.cf.br()' "$work/flow.sema"
if grep -Fq 'jiang.syntax.' "$work/flow.sema"; then exit 1; fi
# 同批文件的完成顺序不得影响符号编号和首个诊断。后发现的文件先结束时也沿用导入顺序。
batch="$work/file_batch"
mkdir -p "$batch"
cat >"$batch/main.jiang" <<'END'
alias first = import "./first.jiang";
alias second = import "./second.jiang";
Int main() { first.read() + second.read() }
END
printf 'public Int read() { 20 }\n' >"$batch/first.jiang"
printf 'public Int read() { 22 }\n' >"$batch/second.jiang"
"$JIANGC" --dump-core -o "$batch/before.ir" "$batch/main.jiang"
"$JIANGC" --dump-core -o "$batch/after.ir" "$batch/main.jiang"
cmp "$batch/before.ir" "$batch/after.ir"
# 字符串和注释不会引入核心模块。另一个文件中的真实标识符即使同名也必须触发加载。
printf 'public Int read() { _ text = "hash"; 20 } // Equatable\n' >"$batch/first.jiang"
"$JIANGC" --dump-resolution -o "$batch/literal.ir" "$batch/main.jiang"
if grep -Fq '@<traits>' "$batch/literal.ir"; then exit 1; fi
printf 'Int hash() { 22 }\npublic Int read() { hash() }\n' >"$batch/second.jiang"
"$JIANGC" --dump-resolution -o "$batch/identifier.ir" "$batch/main.jiang"
grep -Fq '@<traits>::@<types>::@Equatable' "$batch/identifier.ir"
awk 'BEGIN { for (i=0; i<2048; ++i) print "// padding" }' >>"$batch/first.jiang"
printf "Int bad() { 'abc' }\n" >>"$batch/first.jiang"
printf 'Int bad() { "unterminated\n' >>"$batch/second.jiang"
if "$JIANGC" --check "$batch/main.jiang" >"$batch/issues" 2>&1; then exit 1; fi
grep -Fq 'first.jiang:' "$batch/issues"
grep -Fq 'invalid_char_literal' "$batch/issues"
if grep -Fq 'second.jiang:' "$batch/issues"; then exit 1; fi

cycle=test/rebuild/check/direct_ir_recursion.jiang
"$JIANGC" --emit-llvm -o "$work/cycle.ll" "$cycle"
test "$(grep -c '^define internal ' "$work/cycle.ll")" = 3
"$JIANGC" --emit-llvm -o "$work/repeat.ll" "$cycle"
cmp "$work/cycle.ll" "$work/repeat.ll"
if [ "${TEST_JOBS:-}" != 1 ]; then
  trap - EXIT
  wait "$isolation_pid"
fi
echo 'PASS direct syntax IR, isolated dependencies, selected function and lowering stages'
