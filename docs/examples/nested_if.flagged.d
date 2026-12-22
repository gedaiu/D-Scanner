void countActive(bool ready, bool active, ref int count)
{
	if (ready)
	{
		if (active) count++; /+
		^^ [warn]: Nested if statement; use early returns or combine conditions. +/
	}
}
