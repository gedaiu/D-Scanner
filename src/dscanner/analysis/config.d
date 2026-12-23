//          Copyright Brian Schott (Hackerpilot) 2014.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.config;

import inifiled;
import std.exception : enforce;

/// Returns: A default configuration.
StaticAnalysisConfig defaultStaticAnalysisConfig()
{
	StaticAnalysisConfig config;
	return config;
}

/// Describes how a check is operated.
enum Check: string
{
	/// Check is disabled.
	disabled    = "disabled",
	/// Check is enabled.
	enabled     = "enabled",
	/// Check is enabled but not operated in the unittests.
	skipTests   = "skip-unittest"
}

/// Places a setting inside the block of a check in dscanner.yaml, under a name of its own.
struct YamlOption
{
	/// The dscanner.yaml name of the check that reads the setting
	string check;

	/// The name of the setting inside that check's block
	string name;

	/// Whether the comma-separated value is written as a YAML list
	bool isList;
}

/// Places a setting in the `format` block of dscanner.yaml.
struct YamlFormat
{
	/// The name of the setting inside the `format` block
	string name;
}

/// Marks a check that has no effect, which dscanner.yaml does not accept.
enum YamlAbsent;

/// Applies `--skipTests` to enabled checks.
void enabled2SkipTests(ref StaticAnalysisConfig config)
{
	foreach (mem; __traits(allMembers, StaticAnalysisConfig))
	{
		static if (is(typeof(__traits(getMember, StaticAnalysisConfig, mem))))
			static if (is(typeof(__traits(getMember, config, mem)) == string))
		{
			if (__traits(getMember, config, mem) == Check.enabled)
			{
				__traits(getMember, config, mem) = Check.skipTests;
			}
		}
	}
}

/// Default range functions matched by `raw_loop_check`.
enum RAW_LOOP_FUNCTIONS = "map,filter,each,reduce,fold,any,all,count,countUntil,canFind,find,until,"
	~ "minElement,maxElement,sum";

/// Creates a configuration with all checks switched off.
StaticAnalysisConfig disabledConfig()
{
	StaticAnalysisConfig config;

	foreach (mem; __traits(allMembers, StaticAnalysisConfig))
	{
		static if (is(typeof(__traits(getMember, StaticAnalysisConfig, mem))))
		static if (is(typeof(__traits(getMember, config, mem)) == string))
			__traits(getMember, config, mem) = Check.disabled;
	}

	return config;
}

/// Selects checks and supplies their thresholds and formatting preferences.
@INI("Configure which static analysis checks are enabled", "analysis.config.StaticAnalysisConfig")
struct StaticAnalysisConfig
{
	/// Validates declaration names against Phobos naming conventions.
	@INI("Check variable, class, struct, interface, union, and function names against the Phobos style guide")
	string style_check = Check.enabled;

	/// Pattern accepted for package and module identifiers.
	@INI("Regular expression that every module and package name must match for style_check")
	@YamlOption("style", "module_name_regex")
	string module_name_regex = `^[\p{Ll}_\d]+$`;

	/// Detects array literals that allocate needlessly.
	@INI("Check for array literals that cause unnecessary allocation")
	string enum_array_literal_check = Check.enabled;

	/// Flags exception handlers that mask errors.
	@INI("Check for poor exception handling practices")
	string exception_check = Check.enabled;

	/// Flags the obsolete delete expression.
	@INI("Check for use of the deprecated 'delete' keyword")
	string delete_check = Check.enabled;

	/// Retained for configurations predating the removal of floating-point comparison operators.
	@INI("Has no effect, the old floating point operators were removed from D")
	@YamlAbsent
	string float_operator_check = Check.enabled;

	/// Flags hard-to-read numeric literals.
	@INI("Check number literals for readability")
	string number_style_check = Check.enabled;

	/// Validates qualifiers on standard Object methods.
	@INI("Checks that opEquals, opCmp, toHash, and toString are either const, immutable, or inout.")
	string object_const_check = Check.enabled;

	/// Detects ranges written with reversed bounds.
	@INI("Checks for .. expressions where the left side is larger than the right.")
	string backwards_range_check = Check.enabled;

	/// Finds identical alternatives in conditional expressions or statements.
	@INI("Checks for if statements whose 'then' block is the same as the 'else' block")
	string if_else_same_check = Check.enabled;

	/// Detects suspicious constructor declarations.
	@INI("Checks for some problems with constructors")
	string constructor_check = Check.enabled;

	/// Reports variables with no observed use.
	@INI("Checks for unused variables")
	string unused_variable_check = Check.enabled;

	/// Reports labels that no jump references.
	@INI("Checks for unused labels")
	string unused_label_check = Check.enabled;

	/// Reports parameters unused by their function.
	@INI("Checks for unused function parameters")
	string unused_parameter_check = Check.enabled;

	/// Legacy option for duplicate attributes now diagnosed by the compiler.
	@INI("Has no effect, dmd reports duplicate attributes")
	@YamlAbsent
	string duplicate_attribute = Check.enabled;

	/// Requires paired equality and hash implementations.
	@INI("Checks that opEquals and toHash are both defined or neither are defined")
	string opequals_tohash_check = Check.enabled;

	/// Detects potential underflow in length arithmetic.
	@INI("Checks for subtraction from .length properties")
	string length_subtraction_check = Check.enabled;

	/// Flags declarations that shadow built-in properties.
	@INI("Checks for methods or properties whose names conflict with built-in properties")
	string builtin_property_names_check = Check.enabled;

	/// Flags ambiguous inline assembly syntax.
	@INI("Checks for confusing code in inline asm statements")
	string asm_style_check = Check.enabled;

	/// Detects logical expressions whose grouping is unclear.
	@INI("Checks for confusing logical operator precedence")
	string logical_precedence_check = Check.enabled;

	/// Requires Ddoc for public API declarations.
	@INI("Checks for undocumented public declarations")
	string undocumented_declaration_check = Check.enabled;

	/// Validates the placement of function type qualifiers.
	@INI("Checks for poor placement of function attributes")
	string function_attribute_check = Check.enabled;

	/// Legacy option for comma expression results now checked by the compiler.
	@INI("Has no effect, dmd reports using the result of a comma expression")
	@YamlAbsent
	string comma_expression_check = Check.enabled;

	/// Flags local imports that could hide local symbols.
	@INI("Checks for local imports that are too broad. Only accurate when checking code used with D "
		~ "versions older than 2.071.0")
	string local_import_check = Check.disabled;

	/// Finds mutable declarations whose values never change.
	@INI("Checks for variables that could be declared immutable")
	string could_be_immutable_check = Check.enabled;

	/// Reserved for the legacy redundant conditional check.
	@INI("Has no effect, the redundant if check is not ported to dmd yet")
	@YamlAbsent
	string redundant_if_check = Check.enabled;

	/// Reports parentheses that add no grouping.
	@INI("Checks for redundant parenthesis")
	string redundant_parens_check = Check.enabled;

	/// Flags calls whose argument names suggest a different parameter order.
	@INI("Checks for mismatched argument and parameter names")
	string mismatched_args_check = Check.enabled;

	/// Detects names shared by labels and variables.
	@INI("Checks for labels with the same name as variables")
	string label_var_same_name_check = Check.enabled;

	/// Enforces the configured line width.
	@INI("Checks for lines longer than `max_line_length` characters")
	string long_line_check = Check.enabled;

	/// Column limit used when checking or wrapping lines.
	@INI("The maximum line length used in `long_line_check`.")
	@YamlFormat("max_line_length")
	int max_line_length = 120;

	/// Detects writes through auto ref parameters.
	@INI("Checks for assignment to auto-ref function parameters")
	string auto_ref_assignment_check = Check.enabled;

	/// Validates the empty property of infinite ranges.
	@INI("Checks for incorrect infinite range definitions")
	string incorrect_infinite_range_check = Check.enabled;

	/// Detects assertions that cannot fail.
	@INI("Checks for asserts that are always true")
	string useless_assert_check = Check.enabled;

	/// Flags aliases written with the name after the target.
	@INI("Check for uses of the old-style alias syntax")
	string alias_syntax_check = Check.enabled;

	/// Flags runtime else-if branches following static conditions.
	@INI("Checks for else if that should be else static if")
	string static_if_else_check = Check.enabled;

	/// Detects ambiguous lambda bodies.
	@INI("Check for unclear lambda syntax")
	string lambda_return_check = Check.enabled;

	/// Flags inferred return types on functions that return nothing.
	@INI("Check for auto function without return statement")
	string auto_function_check = Check.disabled;

	/// Requires braces around control statement bodies.
	@INI("Check that if|else|for|foreach|while|do|try|catch are always followed by a BlockStatement { }")
	string always_curly_check = Check.disabled;

	/// Flags conditional statements inside other conditionals.
	@INI("Check for if statements nested inside other if statements")
	string nested_if_check = Check.disabled;

	/// Reports long conditional chains that select a single value.
	@INI("Check for if/else if chains whose every branch assigns the same target or returns")
	string else_if_chain_check = Check.disabled;

	/// Requires space around control flow within a statement list.
	@INI("Check that control statements are separated from the surrounding statements by a blank line")
	string statement_spacing_check = Check.disabled;

	/// Detects attributes that can fit on the signature line.
	@INI("Check for function attributes on their own line after the parameter list")
	string attribute_line_check = Check.disabled;

	/// Flags member calls wrapped between an argument and its parentheses.
	@INI("Check for calls wrapped inside their arguments instead of before their member chain")
	string call_wrap_check = Check.disabled;

	/// Detects appending in loops without reserving array capacity.
	@INI("Check for `~=` inside loops on arrays without an earlier `reserve` call")
	string append_in_loop_check = Check.disabled;

	/// Flags ranges copied into arrays solely for iteration.
	@INI("Check for `foreach` over `.array`, which copies a range only to iterate it")
	string array_iteration_check = Check.disabled;

	/// Finds concrete classes with no known subclass in the module.
	@INI("Check for classes that are neither final nor abstract and are not extended in their module")
	string non_final_class_check = Check.disabled;

	/// Class names permitted to remain extensible.
	@INI("Class names that are meant to be extended, for non_final_class_check")
	@YamlOption("non_final_class", "extensible", isList: true)
	string non_final_class_extensible = "";

	/// Flags functions missing an explicit allocation guarantee.
	@INI("Check for functions not marked @nogc, skipping those whose attributes are inferred")
	string missing_nogc_check = Check.disabled;

	/// Flags lambda-based range algorithms better expressed by iteration.
	@INI("Check for range algorithms called with a lambda that a plain loop can replace")
	string raw_loop_check = Check.disabled;

	/// Range algorithm names considered for loop rewrites.
	@INI("Range functions reported by raw_loop_check")
	@YamlOption("raw_loop", "functions", isList: true)
	string raw_loop_functions = RAW_LOOP_FUNCTIONS;

	/// Largest permitted number of else-if arms when selecting a value.
	@INI("Maximum number of else if branches in a chain that only picks a value")
	@YamlOption("else_if_chain", "max")
	int max_else_if = 1;

	/// Reports runtime loops inside loops.
	@INI("Check for loops nested inside other loops")
	string nested_loop_check = Check.disabled;

	/// Finds function bodies that could start with a guard clause.
	@INI("Check for functions whose whole body is a single if statement")
	string early_return_check = Check.disabled;

	/// Limits logical operations in a single condition.
	@INI("Check for conditions with too many && and || operators")
	string max_boolean_operators_check = Check.disabled;

	/// Number of conjunctions and disjunctions allowed per condition.
	@INI("Maximum number of && and || operators in a condition")
	@YamlOption("max_boolean_operators", "max")
	int max_boolean_operators = 2;

	/// Suggests enforce for conditions guarding a throw.
	@INI("Check for if statements that only throw, which could use enforce")
	string enforce_check = Check.disabled;

	/// Reports catch handlers that discard exceptions or use them for branching.
	@INI("Check for catch clauses that swallow exceptions or only branch on them")
	string catch_control_flow_check = Check.disabled;

	/// Detects type-tag dispatch that could use methods instead.
	@INI("Check for switch statements and if chains that dispatch on a tag field such as kind")
	string polymorphism_check = Check.disabled;

	/// Smallest tag dispatch eligible for a diagnostic.
	@INI("Minimum number of branches on a tag field before polymorphism_check warns")
	@YamlOption("polymorphism", "min_branches")
	int min_polymorphism_branches = 3;

	/// Tag types excluded from dispatch analysis.
	@INI("Enums whose dispatch polymorphism_check ignores, such as library tags like Json.Type")
	@YamlOption("polymorphism", "ignored_enums", isList: true)
	string polymorphism_ignored_enums = "";

	/// Limits the length of chained member access.
	@INI("Check for long member access chains (Law of Demeter)")
	string member_chain_check = Check.disabled;

	/// Largest permitted number of counted links.
	@INI("Maximum number of dots in a member access chain")
	@YamlOption("member_chain", "max")
	int max_member_chain = 2;

	/// Operations treated as value transformations in a chain.
	@INI("Member names that act on the value, such as exec, array or front, and are not counted as links")
	@YamlOption("member_chain", "value_steps", isList: true)
	string member_chain_value_steps = "";

	/// Flags identifiers that give little information about their values.
	@INI("Check for vague names such as data, temp or obj")
	string vague_names_check = Check.disabled;

	/// Identifiers considered too vague to use.
	@INI("Names vague_names_check reports")
	@YamlOption("vague_names", "names", isList: true)
	string vague_names = "data,temp,tmp,obj,x,foo,bar,stuff,thing,info";

	/// Type suffixes that give too little information about a type's role.
	@INI("Type-name suffixes vague_names_check reports, such as Manager or Helper")
	@YamlOption("vague_names", "type_suffixes", isList: true)
	string vague_type_suffixes = "Manager,Helper,Util,Utils,Processor,Handler";

	/// Flags negatively phrased names.
	@INI("Check for negatively phrased names such as isNotReady")
	string negative_names_check = Check.disabled;

	/// Negative names accepted by convention.
	@INI("Names the negative_names check accepts")
	@YamlOption("negative_names", "allowed", isList: true)
	string negative_names_allowed = "";

	/// Requires an explicit return type when it can be named.
	@INI("Check for auto return types on functions whose return type can be named")
	string explicit_return_type_check = Check.disabled;

	/// Detects flag parameters and unlabelled boolean arguments.
	@INI("Check for bool parameters and bare true or false arguments")
	string flag_params_check = Check.disabled;

	/// Calls for which boolean values are accepted without a label.
	@INI("Function names whose bool parameters and arguments are values, not flags, for flag_params_check")
	@YamlOption("flag_params", "ignored_calls", isList: true)
	string flag_params_ignored_calls = "";

	/// Detects changes to by-value parameters.
	@INI("Check for assignments to function parameters")
	string param_mutation_check = Check.disabled;

	/// Requires module functions to follow their first caller.
	@INI("Check for module-level functions declared above the function that first calls them")
	string callee_below_caller_check = Check.disabled;

	/// Reports local variables declared too early.
	@INI("Check for local variables declared far from their first use")
	string declare_near_use_check = Check.disabled;

	/// Allowed line distance between declaration and first use.
	@INI("Maximum number of lines between a local variable declaration and its first use")
	@YamlOption("declare_near_use", "max_distance")
	int max_declaration_distance = 5;

	/// Limits comment length separately for each comment syntax.
	@INI("Check for comments longer than the limit set for their kind")
	string max_comment_lines_check = Check.disabled;

	/// Line limit for consecutive ordinary line comments.
	@INI("Maximum number of lines in a // comment run; -1 means unlimited")
	@YamlOption("max_comment_lines", "line")
	int max_line_comment_lines = 5;

	/// Line limit for ordinary block comments.
	@INI("Maximum number of lines in a /* */ comment; -1 means unlimited")
	@YamlOption("max_comment_lines", "block")
	int max_block_comment_lines = 5;

	/// Line limit for ordinary nesting comments.
	@INI("Maximum number of lines in a /+ +/ comment; -1 means unlimited")
	@YamlOption("max_comment_lines", "nesting")
	int max_nesting_comment_lines = 5;

	/// Line limit for consecutive Ddoc line comments.
	@INI("Maximum number of lines in a /// comment run; -1 means unlimited")
	@YamlOption("max_comment_lines", "doc_line")
	int max_doc_line_comment_lines = -1;

	/// Line limit for Ddoc block comments.
	@INI("Maximum number of lines in a /** */ comment; -1 means unlimited")
	@YamlOption("max_comment_lines", "doc_block")
	int max_doc_block_comment_lines = -1;

	/// Line limit for nesting Ddoc comments.
	@INI("Maximum number of lines in a /++ +/ comment; -1 means unlimited")
	@YamlOption("max_comment_lines", "doc_nesting")
	int max_doc_nesting_comment_lines = -1;

	/// Detects disabled D statements in comments.
	@INI("Check for comments that contain D code")
	string commented_code_check = Check.disabled;

	/// Flags comments attached to closing braces.
	@INI("Check for comments after closing braces such as } // end if")
	string closing_brace_comment_check = Check.disabled;

	/// Detects classes combining behavior and exposed mutable data.
	@INI("Check for classes that mix public mutable fields with methods")
	string hybrid_class_check = Check.disabled;

	/// Finds state and operations that belong together in a separate type.
	@INI("Check for private members, accessors, field clumps and private helpers that hint at a hidden concept")
	string hidden_concept_check = Check.disabled;

	/// Rejects imports from configured modules and packages.
	@INI("Check for imports of modules listed in forbidden_imports")
	string forbidden_imports_check = Check.disabled;

	/// Module and package names barred from imports.
	@INI("Modules or packages that must not be imported")
	@YamlOption("forbidden_imports", "imports", isList: true)
	string forbidden_imports = "";

	/// Validates dependencies against the project's layer definitions.
	@INI("Check that imports follow the module layering declared in layers.json")
	string cross_layer_import_check = Check.disabled;

	/// Layer configuration path, or empty to discover it from the source file.
	@INI("Path to the layers.json for cross_layer_import_check; empty searches upward from each file")
	@YamlOption("cross_layer_import", "layers_file")
	string layers_file = "";

	/// Detects recurring parameter groups and repeated primitive types.
	@INI("Check for parameter groups shared by several functions and for runs of same-typed primitive parameters")
	string parameter_clump_check = Check.disabled;

	/// Smallest shared parameter group worth reporting.
	@INI("Smallest group of parameters, in any order, that parameter_clump_check reports when two functions share it")
	@YamlOption("parameter_clump", "min_size")
	int parameter_clump_min_size = 3;

	/// Smallest run of equal primitive types worth reporting.
	@INI("Smallest number of same-typed primitive parameters that parameter_clump_check reports")
	@YamlOption("parameter_clump", "min_same_primitive")
	int parameter_clump_min_same_primitive = 3;

	/// Flags methods dominated by accesses to another object's members.
	@INI("Check for methods that use another object's members more than their own")
	string feature_envy_check = Check.disabled;

	/// Minimum foreign accesses before a method can be reported.
	@INI("Smallest number of uses of one other object that feature_envy_check reports")
	@YamlOption("feature_envy", "min_accesses")
	int feature_envy_min_accesses = 5;

	/// Required ratio of foreign accesses to accesses on the receiver.
	@INI("How many times more a method must use the other object than its own members before "
		~ "feature_envy_check reports it")
	@YamlOption("feature_envy", "ratio")
	int feature_envy_ratio = 2;

	/// Foreign types exempt from the member access comparison.
	@INI("Types feature_envy_check ignores, such as library types the code cannot extend")
	@YamlOption("feature_envy", "ignored_types", isList: true)
	string feature_envy_ignored_types = "";

	/// Detects unused names in selective and renamed imports.
	@INI("Check for selective or renamed imports whose names are never used")
	string unused_imports_check = Check.disabled;

	/// Detects matching syntax trees despite renamed identifiers.
	@INI("Check for structurally duplicated code, even when names differ")
	string duplicate_code_check = Check.disabled;

	/// Minimum syntax tree size for a clone candidate.
	@INI("Smallest subtree or statement window, in AST nodes, that duplicate_code_check reports")
	@YamlOption("duplicate_code", "min_nodes")
	int min_clone_nodes = 25;

	/// Allows clone matching across different literal values.
	@INI("Treat copies that differ only in literal values as duplicates")
	@YamlOption("duplicate_code", "ignore_literals")
	bool clone_ignore_literals = false;

	/// Validates blank lines between adjacent declarations.
	@INI("Check for exactly one blank line around declarations with a body, and at most one elsewhere")
	string declaration_spacing_check = Check.disabled;

	/// Flags test names phrased with the word should.
	@INI("Check for \"should\" in unittest doc comments and trial it/describe names")
	string test_name_should_check = Check.disabled;

	/// Detects branching in test bodies.
	@INI("Check for if, switch and ?: inside unittests and trial it/describe/describeCredentialsRule calls")
	string test_conditionals_check = Check.disabled;

	/// Detects iteration in test bodies.
	@INI("Check for loops inside unittests and trial it/describe/describeCredentialsRule calls")
	string test_loops_check = Check.disabled;

	/// Prefers Ddoc over a string attribute for naming a test.
	@INI("Check for unittests named with a string attribute instead of a /// comment")
	string unittest_string_name_check = Check.disabled;

	/// Limits assertions per unittest block.
	@INI("Check for unittest blocks with too many asserts")
	string max_asserts_check = Check.disabled;

	/// Largest permitted assertion count in a unittest.
	@INI("Maximum number of asserts in one unittest block")
	@YamlOption("max_asserts", "max")
	int max_asserts = 10;

	/// Detects tests that depend on the clock or unseeded randomness.
	@INI("Check for wall-clock time and unseeded randomness in unittest blocks")
	string nondeterministic_tests_check = Check.disabled;

	/// Checks declared module names against source locations.
	@INI("Check that the module declaration matches the file path")
	string module_name_matches_file_check = Check.disabled;

	/// Flags re-export-only modules outside package files.
	@INI("Check for modules that only contain public imports, outside package.d")
	string public_import_only_module_check = Check.disabled;

	/// Requires test modules to import their inferred subject.
	@INI("Check that a test module imports the module it is named after")
	string test_imports_subject_check = Check.disabled;

	/// Detects classes that only delegate to one member.
	@INI("Check for classes that only forward every call to a single field")
	string forwarding_class_check = Check.disabled;

	/// Requires timeouts on supported HTTP client calls.
	@INI("Check for std.net.curl and vibe.d HTTP requests without a timeout")
	string http_timeout_check = Check.disabled;

	/// Requires imports in a scope to be sorted.
	@INI("Check for sortedness of imports")
	string imports_sortedness = Check.disabled;

	/// Checks the attributes applied to unit tests.
	@INI("Check for explicitly annotated unittests")
	string explicitly_annotated_unittests = Check.disabled;

	/// Checks documentation against public function signatures.
	@INI("Check for properly documented public functions (Returns, Params)")
	string properly_documented_public_functions = Check.disabled;

	/// Detects final annotations that have no effect.
	@INI("Check for useless usage of the final attribute")
	string final_attribute_check = Check.enabled;

	/// Flags virtual dispatch during construction.
	@INI("Check for virtual calls in the class constructors")
	string vcall_in_ctor = Check.enabled;

	/// Detects explicit initializers that repeat default initialization.
	@INI("Check for useless user defined initializers")
	string useless_initializer = Check.disabled;

	/// Requires opening braces on their own lines.
	@INI("Check allman brace style")
	string allman_braces_check = Check.disabled;

	/// Flags declaration attributes that have no effect.
	@INI("Check for redundant attributes")
	string redundant_attributes_check = Check.enabled;

	/// Requires documented examples for public declarations.
	@INI("Check public declarations without a documented unittest")
	string has_public_example = Check.disabled;

	/// Requires assertion failures to explain their cause.
	@INI("Check for asserts without an explanatory message")
	string assert_without_msg = Check.disabled;

	/// Checks alignment of template constraints.
	@INI("Check indent of if constraints")
	string if_constraints_indent = Check.disabled;

	/// Restricts trusted annotations to individual functions.
	@INI("Check for @trusted applied to a bigger scope than a single function")
	string trust_too_much = Check.enabled;

	/// Detects unnecessary variable storage modifiers.
	@INI("Check for redundant storage classes on variable declarations")
	string redundant_storage_classes = Check.enabled;

	/// Detects discarded function results.
	@INI("Check for unused function return values")
	string unused_result = Check.enabled;

	/// Limits the number of independent paths through a function.
	@INI("Enable cyclomatic complexity check")
	string cyclomatic_complexity = Check.disabled;

	/// Largest permitted cyclomatic complexity.
	@INI("Maximum cyclomatic complexity after which to issue warnings")
	@YamlOption("cyclomatic_complexity", "max")
	int max_cyclomatic_complexity = 50;

	/// Reports disabled functions that still define a body.
	@INI("Check for function bodies on disabled functions")
	string body_on_disabled_func_check = Check.enabled;

	/// Per-check rules for including or excluding modules.
	@INI("Module-specific filters")
	ModuleFilters filters;

	/// Brace placement used by generated edits.
	@INI("Formatting brace style for automatic fixes (allman, otbs, stroustrup, knr)")
	@YamlFormat("brace_style")
	string brace_style = "allman";

	/// Indentation characters used by generated edits.
	@INI("Formatting indentation style for automatic fixes (tab, space)")
	@YamlFormat("indentation")
	string indentation_style = "tab";

	/// Spaces per indentation level or displayed tab.
	@INI("Formatting indentation width for automatic fixes (space count, otherwise how wide a tab is)")
	@YamlFormat("indentation_width")
	int indentation_width = 4;

	/// Line ending sequence used by generated edits.
	@INI("Formatting line ending character (lf, cr, crlf)")
	@YamlFormat("eol")
	string eol_style = "lf";

	auto getAutoFixFormattingConfig() const
	{
		import dscanner.analysis.base : AutoFixFormatting;
		import std.array : array;
		import std.conv : to;
		import std.range : repeat;

		enforce(indentation_width >= 0, "invalid negative indentation_width");

		AutoFixFormatting ret;
		ret.braceStyle = brace_style.to!(AutoFixFormatting.BraceStyle);
		ret.indentationWidth = indentation_width;

		switch (indentation_style)
		{
		case "tab":
			ret.indentation = "\t";
			break;
		case "space":
			static immutable string someSpaces = "                ";

			if (indentation_width < someSpaces.length)
			{
				ret.indentation = someSpaces[0 .. indentation_width];
			}
			else
				ret.indentation = ' '.repeat(indentation_width).array;

			break;
		default:
			throw new Exception("invalid indentation_style: '" ~ indentation_style ~ "' (expected tab or space)");
		}

		switch (eol_style)
		{
		case "lf":
		case "LF":
			ret.eol = "\n";
			break;
		case "cr":
		case "CR":
			ret.eol = "\r";
			break;
		case "crlf":
		case "CRLF":
			ret.eol = "\r\n";
			break;
		default:
			throw new Exception("invalid eol_style: '" ~ eol_style ~ "' (expected lf, cr or crlf)");
		}

		return ret;
	}
}

private template moduleFiltersMixin(A)
{
	const string moduleFiltersMixin = () {
		import std.array : appender;

		auto fields = appender!string();

		foreach (mem; __traits(allMembers, StaticAnalysisConfig))
		{
			static if (is(typeof(__traits(getMember, StaticAnalysisConfig, mem)) == string))
				fields.put(`@INI("Exclude/Import modules") string[] ` ~ mem ~ ";\n");
		}

		return fields.data;
	}();
}

/// Module name filters indexed by check.
@INI("ModuleFilters for selectively enabling (+std) and disabling (-std.internal) individual checks",
	"analysis.config.ModuleFilters")
struct ModuleFilters
{
	mixin(moduleFiltersMixin!int);
}
