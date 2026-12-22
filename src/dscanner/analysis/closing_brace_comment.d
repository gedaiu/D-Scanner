module dscanner.analysis.closing_brace_comment;

import dscanner.analysis.base;
import dscanner.analysis.source_range : isWithin, lineStartOf, unittestExtents;

/// Checks for comments placed after a closing brace, such as `} // end if`
extern (C++) class ClosingBraceCommentCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"closing_brace_comment_check";

	enum string KEY = "dscanner.style.closing_brace_comment";
	enum string MESSAGE = "Comment after a closing brace; shorten the block or extract a function instead.";

	extern (D) this(string fileName, bool skipTests = false)
	{
		super(fileName, skipTests);
	}

	override void visit(AST.Module)
	{
		const skipped = skipTests ? unittestExtents(source) : null;

		foreach (comment; commentsAfterClosingBrace(source))
		{
			if (!skipped.isWithin(comment[0]))
			{
				addErrorMessage(comment, KEY, MESSAGE);
		}
			}
	}
}

private size_t[2][] commentsAfterClosingBrace(const(char)[] source)
{
	import dscanner.analysis.source_range : tokensFrom;
	import dmd.tokens : TOK;
	import std.string : lineSplitter;

	size_t[2][] comments;
	bool followsLineStartBrace;
	bool followsBraceSemicolon;
	size_t braceOffset;

	foreach (token; tokensFrom(source, 0, true))
	{
		const isCommentOnBraceLine = token.value == TOK.comment && (followsLineStartBrace || followsBraceSemicolon)
			&& lineStartOf(source, token.start) <= braceOffset;

		if (isCommentOnBraceLine)
		{
			comments ~= [token.start, token.start + source[token.start .. token.end].lineSplitter.front.length];
		}

		followsBraceSemicolon = token.value == TOK.semicolon && followsLineStartBrace;
		followsLineStartBrace = token.value == TOK.rightCurly && startsLine(source, token.start);

		if (followsLineStartBrace)
		{
			braceOffset = token.start;
		}
	}

	return comments;
}

private bool startsLine(const(char)[] source, size_t offset)
{
	import std.algorithm : all;
	import std.uni : isWhite;

	return source[lineStartOf(source, offset) .. offset].all!isWhite;
}

version (unittest)
{
	import dscanner.analysis.config : Check, StaticAnalysisConfig, disabledConfig;

	private StaticAnalysisConfig enabledConfig()
	{
		auto config = disabledConfig();
		config.closing_brace_comment_check = Check.enabled;
		return config;
	}
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = enabledConfig();

	assertAnalyzerWarnings(q{
		void f()
		{
			if (a)
			{
				b();
			} // [warn]: Comment after a closing brace; shorten the block or extract a function instead.
		}
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = enabledConfig();

	assertAnalyzerWarnings(q{
		void f() {} // stub
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = enabledConfig();

	assertAnalyzerWarnings(q{
		void f()
		{
		}
		// next line
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = enabledConfig();

	assertAnalyzerWarnings(q{
		struct S
		{
			int a;
		}; // [warn]: Comment after a closing brace; shorten the block or extract a function instead.
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = enabledConfig();

	assertAnalyzerWarnings(q{
		void f()
		{
			while (a)
			{
				b();
			} // [warn]: Comment after a closing brace; shorten the block or extract a function instead.
		} // [warn]: Comment after a closing brace; shorten the block or extract a function instead.
	}c, sac);

	assertAnalyzerWarnings(q{
		void f()
		{
		} /* end */ /+
		  ^^^^^^^^^ [warn]: Comment after a closing brace; shorten the block or extract a function instead. +/

		void g()
		{
		} /+ end +/ /+
		  ^^^^^^^^^ [warn]: Comment after a closing brace; shorten the block or extract a function instead. +/
	}c, sac);

	assertAnalyzerWarnings(q{
		void f()
		{
		} /// [warn]: Comment after a closing brace; shorten the block or extract a function instead.
	}c, sac);

	assertAnalyzerWarnings(q{
		void f()
		{
		} /** doc */ /+
		  ^^^^^^^^^^ [warn]: Comment after a closing brace; shorten the block or extract a function instead. +/
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = enabledConfig();

	assertAnalyzerWarnings(q{
		void f()
		{
		} /* first line /+
		  ^^^^^^^^^^^^^^^^ [warn]: Comment after a closing brace; shorten the block or extract a function instead. +/
		  second line */
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = enabledConfig();

	assertAnalyzerWarnings(q{
		void f()
		{
			if (a)
			{
				b();
			} else { // opening brace of else
				c();
			}
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void f() {} // stub
		void g() { } /* stub */
		void h() {} /+ stub +/
		void i() {}; // stub
	}c, sac);

	assertAnalyzerWarnings(q{
		void f()
		{
			if (x) { y(); } // why
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void f()
		{
		}
		// comment on the next line
		/* block on the next line */
		/// doc on the next line
		void g() {}
	}c, sac);

	assertAnalyzerWarnings(q{
		void f()
		{ // opening brace comment
			g();
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void f()
		{
			g();
		} int x; // code follows the brace
	}c, sac);

	assertAnalyzerWarnings(q{
		void f()
		{
			run(delegate()
			{
				g();
			}); // the parenthesis is code after the brace
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void f()
		{
			run(() {
				g();
			}); // lambda closed
		}
	}c, sac);

	assertAnalyzerWarnings(q{
		void f()
		{
			g();
		};; // two semicolons are code after the brace
	}c, sac);

	assertAnalyzerWarnings(q{
		void f()
		{
		}	  
		// trailing whitespace after the brace, comment on the next line
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	const sac = enabledConfig();

	assertAnalyzerWarnings(q{
		string a = "}
		// not a comment";
		string b = "} // inside a string";
		char c = '}'; // after a char literal
		string d = `} // inside a wysiwyg string`;
		string e = q{
			{
			} // inside a token string
		};
	}c, sac);

	assertAnalyzerWarnings(q{
		string tokens = q{
			int x;
		}; // the brace ends the token string
	}c, sac);
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarnings = assertAnalyzerWarningsDMD;

	auto skipping = disabledConfig();
	skipping.closing_brace_comment_check = Check.skipTests;

	assertAnalyzerWarnings(q{
		unittest
		{
			if (true)
			{
			} // end if
		}
	}c, skipping);

	assertAnalyzerWarnings(q{
		void f()
		{
		} // [warn]: Comment after a closing brace; shorten the block or extract a function instead.
		unittest {}
	}c, skipping);

	assertAnalyzerWarnings(q{
		version (unittest) enum testing = true;
		void f()
		{
			if (true)
			{
			} // [warn]: Comment after a closing brace; shorten the block or extract a function instead.
		}
	}c, skipping);

	assertAnalyzerWarnings("void f() {\r} // [warn]: Comment after a closing brace; shorten the block or extract a function instead.\r",
		enabledConfig());

	assertAnalyzerWarnings("void f() {\n} // [warn]: Comment after a closing brace; shorten the block or extract a function instead.\xE2\x80\xA8int n;\n",
		enabledConfig());
}
