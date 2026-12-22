int[] doubleScores(int[] scores)
{
	int[] doubled;
	doubled.reserve(scores.length);
	foreach (score; scores)
		doubled ~= score * 2;
	return doubled;
}
