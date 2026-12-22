unittest
{
	const names = ["Ada"];
	if (names.length) assert(names[0] == "Ada"); /+
	^^ [warn]: Conditional inside a test; split it into one test per branch. +/
}
