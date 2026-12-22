void addBonus(ref int score)
{
	if (score > 0) score++; /+
	               ^^^^^^^^ [warn]: if must be follow by a BlockStatement aka. { } +/
}
