void roundDown(ref int score, int step) { score = score / step * step; }

void update(ref int score)
{
	score.roundDown(
		10); /+
^^^^^ [warn]: Break the line before the member chain instead of inside the call arguments. +/
}
