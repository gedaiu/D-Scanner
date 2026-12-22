int[] doubleScores(int[] scores)
{
	int[] doubled;
	foreach (score; scores)
		doubled ~= score * 2; /+
		^^^^^^^ [warn]: `doubled ~=` inside a loop reallocates as the array grows; call `doubled.reserve` before the loop. +/
	return doubled;
}
