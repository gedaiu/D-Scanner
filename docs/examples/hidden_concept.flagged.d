class Counter
{
	private int count; /+
	            ^^^^^ [warn]: Field `count` is private; make it public, or move it with the code that uses it into its own type. +/
}
