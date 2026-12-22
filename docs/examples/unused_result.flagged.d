int nextScore(int score) { return score + 1; }

void advance(ref int score)
{
	nextScore(score); /+
	^^^^^^^^^ [warn]: Function return value is discarded +/
}
