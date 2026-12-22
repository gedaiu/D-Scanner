int nextScore(int score) { return score + 1; }

void advance(ref int score)
{
	score = nextScore(score);
}
