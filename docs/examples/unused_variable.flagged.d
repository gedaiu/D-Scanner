int doubled(int score)
{
	int bonus = 2; /+
	    ^^^^^ [warn]: Variable bonus is never used. +/
	return score * 2;
}
