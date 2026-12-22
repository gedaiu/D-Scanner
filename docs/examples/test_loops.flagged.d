unittest
{
	const scores = [2, 4];
	foreach (score; scores) assert(score % 2 == 0); /+
	^^^^^^^ [warn]: Loop inside a test; write one test per case or assert on the whole range. +/
}
