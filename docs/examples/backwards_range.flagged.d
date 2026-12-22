int[] middle(int[] scores)
{
	return scores[3 .. 1]; /+
	              ^^^^^^ [warn]: 3 is larger than 1. This slice is likely incorrect. +/
}
