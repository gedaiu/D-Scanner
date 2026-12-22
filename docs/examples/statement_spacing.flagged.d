int firstScore(int[] scores)
{
	const count = scores.length;
	if (count == 0) /+
	^^ [warn]: Separate this statement from the previous one with a blank line. +/
		return 0;

	return scores[0];
}
