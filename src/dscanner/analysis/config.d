//          Copyright Brian Schott (Hackerpilot) 2014.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          http://www.boost.org/LICENSE_1_0.txt)

module dscanner.analysis.config;

import inifiled;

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

/// Applies the --skipTests switch, allowing to call Dscanner without config
/// and less noise related to the unittests.
void enabled2SkipTests(ref StaticAnalysisConfig config)
{
	foreach (mem; __traits(allMembers, StaticAnalysisConfig))
	{
		static if (is(typeof(__traits(getMember, StaticAnalysisConfig, mem))))
			static if (is(typeof(__traits(getMember, config, mem)) == string))
		{
			if (__traits(getMember, config, mem) == Check.enabled)
				__traits(getMember, config, mem) = Check.skipTests;
		}
	}
}

/// Returns a config with all the checks disabled.
/// Range functions reported by raw_loop_check when the configuration does not list its own
enum RAW_LOOP_FUNCTIONS = "map,filter,each,reduce,fold,any,all,count,countUntil,canFind,find,until,minElement,maxElement,sum";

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

@INI("Configure which static analysis checks are enabled", "analysis.config.StaticAnalysisConfig")
struct StaticAnalysisConfig
{
	@INI("Check variable, class, struct, interface, union, and function names against the Phobos style guide")
	string style_check = Check.enabled;

	@INI("Regular expression that every module and package name must match for style_check")
	string module_name_regex = `^[\p{Ll}_\d]+$`;

	@INI("Check for array literals that cause unnecessary allocation")
	string enum_array_literal_check = Check.enabled;

	@INI("Check for poor exception handling practices")
	string exception_check = Check.enabled;

	@INI("Check for use of the deprecated 'delete' keyword")
	string delete_check = Check.enabled;

	@INI("Has no effect, the old floating point operators were removed from D")
	string float_operator_check = Check.enabled;

	@INI("Check number literals for readability")
	string number_style_check = Check.enabled;

	@INI("Checks that opEquals, opCmp, toHash, and toString are either const, immutable, or inout.")
	string object_const_check = Check.enabled;

	@INI("Checks for .. expressions where the left side is larger than the right.")
	string backwards_range_check = Check.enabled;

	@INI("Checks for if statements whose 'then' block is the same as the 'else' block")
	string if_else_same_check = Check.enabled;

	@INI("Checks for some problems with constructors")
	string constructor_check = Check.enabled;

	@INI("Checks for unused variables")
	string unused_variable_check = Check.enabled;

	@INI("Checks for unused labels")
	string unused_label_check = Check.enabled;

	@INI("Checks for unused function parameters")
	string unused_parameter_check = Check.enabled;

	@INI("Has no effect, dmd reports duplicate attributes")
	string duplicate_attribute = Check.enabled;

	@INI("Checks that opEquals and toHash are both defined or neither are defined")
	string opequals_tohash_check = Check.enabled;

	@INI("Checks for subtraction from .length properties")
	string length_subtraction_check = Check.enabled;

	@INI("Checks for methods or properties whose names conflict with built-in properties")
	string builtin_property_names_check = Check.enabled;

	@INI("Checks for confusing code in inline asm statements")
	string asm_style_check = Check.enabled;

	@INI("Checks for confusing logical operator precedence")
	string logical_precedence_check = Check.enabled;

	@INI("Checks for undocumented public declarations")
	string undocumented_declaration_check = Check.enabled;

	@INI("Checks for poor placement of function attributes")
	string function_attribute_check = Check.enabled;

	@INI("Has no effect, dmd reports using the result of a comma expression")
	string comma_expression_check = Check.enabled;

	@INI("Checks for local imports that are too broad. Only accurate when checking code used with D versions older than 2.071.0")
	string local_import_check = Check.disabled;

	@INI("Checks for variables that could be declared immutable")
	string could_be_immutable_check = Check.enabled;

	@INI("Has no effect, the redundant if check is not ported to dmd yet")
	string redundant_if_check = Check.enabled;

	@INI("Checks for redundant parenthesis")
	string redundant_parens_check = Check.enabled;

	@INI("Checks for mismatched argument and parameter names")
	string mismatched_args_check = Check.enabled;

	@INI("Checks for labels with the same name as variables")
	string label_var_same_name_check = Check.enabled;

	@INI("Checks for lines longer than `max_line_length` characters")
	string long_line_check = Check.enabled;

	@INI("The maximum line length used in `long_line_check`.")
	int max_line_length = 120;

	@INI("Checks for assignment to auto-ref function parameters")
	string auto_ref_assignment_check = Check.enabled;

	@INI("Checks for incorrect infinite range definitions")
	string incorrect_infinite_range_check = Check.enabled;

	@INI("Checks for asserts that are always true")
	string useless_assert_check = Check.enabled;

	@INI("Check for uses of the old-style alias syntax")
	string alias_syntax_check = Check.enabled;

	@INI("Checks for else if that should be else static if")
	string static_if_else_check = Check.enabled;

	@INI("Check for unclear lambda syntax")
	string lambda_return_check = Check.enabled;

	@INI("Check for auto function without return statement")
	string auto_function_check = Check.disabled;

	@INI("Check that if|else|for|foreach|while|do|try|catch are always followed by a BlockStatement { }")
	string always_curly_check = Check.disabled;

	@INI("Check for if statements nested inside other if statements")
	string nested_if_check = Check.disabled;

	@INI("Check for if/else if chains whose every branch assigns the same target or returns")
	string else_if_chain_check = Check.disabled;

	@INI("Check that control statements are separated from the surrounding statements by a blank line")
	string statement_spacing_check = Check.disabled;

	@INI("Check for function attributes on their own line after the parameter list")
	string attribute_line_check = Check.disabled;

	@INI("Check for calls wrapped inside their arguments instead of before their member chain")
	string call_wrap_check = Check.disabled;

	@INI("Check for `~=` inside loops on arrays without an earlier `reserve` call")
	string append_in_loop_check = Check.disabled;

	@INI("Check for `foreach` over `.array`, which copies a range only to iterate it")
	string array_iteration_check = Check.disabled;

	@INI("Check for classes that are neither final nor abstract and are not extended in their module")
	string non_final_class_check = Check.disabled;

	@INI("Comma separated class names that are meant to be extended, for non_final_class_check")
	string non_final_class_extensible = "";

	@INI("Check for functions not marked @nogc, skipping those whose attributes are inferred")
	string missing_nogc_check = Check.disabled;

	@INI("Check for range algorithms called with a lambda that a plain loop can replace")
	string raw_loop_check = Check.disabled;

	@INI("Comma separated range functions reported by raw_loop_check")
	string raw_loop_functions = RAW_LOOP_FUNCTIONS;

	@INI("Maximum number of else if branches in a chain that only picks a value")
	int max_else_if = 1;

	@INI("Check for loops nested inside other loops")
	string nested_loop_check = Check.disabled;

	@INI("Check for functions whose whole body is a single if statement")
	string early_return_check = Check.disabled;

	@INI("Check for conditions with too many && and || operators")
	string max_boolean_operators_check = Check.disabled;

	@INI("Maximum number of && and || operators in a condition")
	int max_boolean_operators = 2;

	@INI("Check for if statements that only throw, which could use enforce")
	string enforce_check = Check.disabled;

	@INI("Check for catch clauses that swallow exceptions or only branch on them")
	string catch_control_flow_check = Check.disabled;

	@INI("Check for switch statements and if chains that dispatch on a tag field such as kind")
	string polymorphism_check = Check.disabled;

	@INI("Minimum number of branches on a tag field before polymorphism_check warns")
	int min_polymorphism_branches = 3;

	@INI("Comma-separated enums whose dispatch polymorphism_check ignores, such as library tags like Json.Type")
	string polymorphism_ignored_enums = "";

	@INI("Check for long member access chains (Law of Demeter)")
	string member_chain_check = Check.disabled;

	@INI("Maximum number of dots in a member access chain")
	int max_member_chain = 2;

	@INI("Comma-separated member names that act on the value, such as exec,array,front, and are not counted as links")
	string member_chain_value_steps = "";

	@INI("Check for vague names such as data, temp or obj")
	string vague_names_check = Check.disabled;

	@INI("Comma-separated list of names vague_names_check reports")
	string vague_names = "data,temp,tmp,obj,x,foo,bar,stuff,thing,info";

	@INI("Comma-separated type-name suffixes vague_names_check reports, such as Manager or Helper")
	string vague_type_suffixes = "Manager,Helper,Util,Utils,Processor,Handler";

	@INI("Check for negatively phrased names such as isNotReady")
	string negative_names_check = Check.disabled;

	@INI("Comma-separated names the negative_names check accepts")
	string negative_names_allowed = "";

	@INI("Check for auto return types on functions whose return type can be named")
	string explicit_return_type_check = Check.disabled;

	@INI("Check for bool parameters and bare true or false arguments")
	string flag_params_check = Check.disabled;

	@INI("Comma separated function names whose bool parameters and arguments are values, not flags, for flag_params_check")
	string flag_params_ignored_calls = "";

	@INI("Check for assignments to function parameters")
	string param_mutation_check = Check.disabled;

	@INI("Check for module-level functions declared above the function that first calls them")
	string callee_below_caller_check = Check.disabled;

	@INI("Check for local variables declared far from their first use")
	string declare_near_use_check = Check.disabled;

	@INI("Maximum number of lines between a local variable declaration and its first use")
	int max_declaration_distance = 5;

	@INI("Check for comments longer than the limit set for their kind")
	string max_comment_lines_check = Check.disabled;

	@INI("Maximum number of lines in a // comment run; -1 means unlimited")
	int max_line_comment_lines = 5;

	@INI("Maximum number of lines in a /* */ comment; -1 means unlimited")
	int max_block_comment_lines = 5;

	@INI("Maximum number of lines in a /+ +/ comment; -1 means unlimited")
	int max_nesting_comment_lines = 5;

	@INI("Maximum number of lines in a /// comment run; -1 means unlimited")
	int max_doc_line_comment_lines = -1;

	@INI("Maximum number of lines in a /** */ comment; -1 means unlimited")
	int max_doc_block_comment_lines = -1;

	@INI("Maximum number of lines in a /++ +/ comment; -1 means unlimited")
	int max_doc_nesting_comment_lines = -1;

	@INI("Check for comments that contain D code")
	string commented_code_check = Check.disabled;

	@INI("Check for comments after closing braces such as } // end if")
	string closing_brace_comment_check = Check.disabled;

	@INI("Check for classes that mix public mutable fields with methods")
	string hybrid_class_check = Check.disabled;

	@INI("Check for private members, accessors, field clumps and private helpers that hint at a hidden concept")
	string hidden_concept_check = Check.disabled;

	@INI("Check for imports of modules listed in forbidden_imports")
	string forbidden_imports_check = Check.disabled;

	@INI("Comma-separated list of modules or packages that must not be imported")
	string forbidden_imports = "";

	@INI("Check that imports follow the module layering declared in layers.json")
	string cross_layer_import_check = Check.disabled;

	@INI("Path to the layers.json for cross_layer_import_check; empty searches upward from each file")
	string layers_file = "";

	@INI("Check for parameter groups shared by several functions and for runs of same-typed primitive parameters")
	string parameter_clump_check = Check.disabled;

	@INI("Smallest group of parameters, in any order, that parameter_clump_check reports when two functions share it")
	int parameter_clump_min_size = 3;

	@INI("Smallest number of same-typed primitive parameters that parameter_clump_check reports")
	int parameter_clump_min_same_primitive = 3;

	@INI("Check for methods that use another object's members more than their own")
	string feature_envy_check = Check.disabled;

	@INI("Smallest number of uses of one other object that feature_envy_check reports")
	int feature_envy_min_accesses = 5;

	@INI("How many times more a method must use the other object than its own members before feature_envy_check reports it")
	int feature_envy_ratio = 2;

	@INI("Comma-separated types feature_envy_check ignores, such as library types the code cannot extend")
	string feature_envy_ignored_types = "";

	@INI("Check for selective or renamed imports whose names are never used")
	string unused_imports_check = Check.disabled;

	@INI("Check for structurally duplicated code, even when names differ")
	string duplicate_code_check = Check.disabled;

	@INI("Smallest subtree or statement window, in AST nodes, that duplicate_code_check reports")
	int min_clone_nodes = 25;

	@INI("Treat copies that differ only in literal values as duplicates")
	bool clone_ignore_literals = false;

	@INI("Check for exactly one blank line around declarations with a body, and at most one elsewhere")
	string declaration_spacing_check = Check.disabled;

	@INI("Check for \"should\" in unittest doc comments and trial it/describe names")
	string test_name_should_check = Check.disabled;

	@INI("Check for if, switch and ?: inside unittests and trial it/describe/describeCredentialsRule calls")
	string test_conditionals_check = Check.disabled;

	@INI("Check for loops inside unittests and trial it/describe/describeCredentialsRule calls")
	string test_loops_check = Check.disabled;

	@INI("Check for unittests named with a string attribute instead of a /// comment")
	string unittest_string_name_check = Check.disabled;

	@INI("Check for unittest blocks with too many asserts")
	string max_asserts_check = Check.disabled;

	@INI("Maximum number of asserts in one unittest block")
	int max_asserts = 10;

	@INI("Check for wall-clock time and unseeded randomness in unittest blocks")
	string nondeterministic_tests_check = Check.disabled;

	@INI("Check that the module declaration matches the file path")
	string module_name_matches_file_check = Check.disabled;

	@INI("Check for modules that only contain public imports, outside package.d")
	string public_import_only_module_check = Check.disabled;

	@INI("Check that a test module imports the module it is named after")
	string test_imports_subject_check = Check.disabled;

	@INI("Check for classes that only forward every call to a single field")
	string forwarding_class_check = Check.disabled;

	@INI("Check for std.net.curl and vibe.d HTTP requests without a timeout")
	string http_timeout_check = Check.disabled;

	@INI("Check for sortedness of imports")
	string imports_sortedness = Check.disabled;

	@INI("Check for explicitly annotated unittests")
	string explicitly_annotated_unittests = Check.disabled;

	@INI("Check for properly documented public functions (Returns, Params)")
	string properly_documented_public_functions = Check.disabled;

	@INI("Check for useless usage of the final attribute")
	string final_attribute_check = Check.enabled;

	@INI("Check for virtual calls in the class constructors")
	string vcall_in_ctor = Check.enabled;

	@INI("Check for useless user defined initializers")
	string useless_initializer = Check.disabled;

	@INI("Check allman brace style")
	string allman_braces_check = Check.disabled;

	@INI("Check for redundant attributes")
	string redundant_attributes_check = Check.enabled;

	@INI("Check public declarations without a documented unittest")
	string has_public_example = Check.disabled;

	@INI("Check for asserts without an explanatory message")
	string assert_without_msg = Check.disabled;

	@INI("Check indent of if constraints")
	string if_constraints_indent = Check.disabled;

	@INI("Check for @trusted applied to a bigger scope than a single function")
	string trust_too_much = Check.enabled;

	@INI("Check for redundant storage classes on variable declarations")
	string redundant_storage_classes = Check.enabled;

	@INI("Check for unused function return values")
	string unused_result = Check.enabled;

	@INI("Enable cyclomatic complexity check")
	string cyclomatic_complexity = Check.disabled;

	@INI("Maximum cyclomatic complexity after which to issue warnings")
	int max_cyclomatic_complexity = 50;

	@INI("Check for function bodies on disabled functions")
	string body_on_disabled_func_check = Check.enabled;

	@INI("Module-specific filters")
	ModuleFilters filters;

	@INI("Formatting brace style for automatic fixes (allman, otbs, stroustrup, knr)")
	string brace_style = "allman";

	@INI("Formatting indentation style for automatic fixes (tab, space)")
	string indentation_style = "tab";

	@INI("Formatting indentation width for automatic fixes (space count, otherwise how wide a tab is)")
	int indentation_width = 4;

	@INI("Formatting line ending character (lf, cr, crlf)")
	string eol_style = "lf";

	auto getAutoFixFormattingConfig() const
	{
		import dscanner.analysis.base : AutoFixFormatting;
		import std.array : array;
		import std.conv : to;
		import std.range : repeat;

		if (indentation_width < 0)
			throw new Exception("invalid negative indentation_width");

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
				ret.indentation = someSpaces[0 .. indentation_width];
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

private template ModuleFiltersMixin(A)
{
	const string ModuleFiltersMixin = () {
		string s;
		foreach (mem; __traits(allMembers, StaticAnalysisConfig))
			static if (is(typeof(__traits(getMember, StaticAnalysisConfig, mem)) == string))
				s ~= `@INI("Exclude/Import modules") string[] ` ~ mem ~ ";\n";

		return s;
	}();
}

@INI("ModuleFilters for selectively enabling (+std) and disabling (-std.internal) individual checks", "analysis.config.ModuleFilters")
struct ModuleFilters
{
	mixin(ModuleFiltersMixin!int);
}
