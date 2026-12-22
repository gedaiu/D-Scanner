void roundDown(ref int score, int step) { score = score / step * step; }

void update(ref int score)
{
	score.roundDown(10);
}
