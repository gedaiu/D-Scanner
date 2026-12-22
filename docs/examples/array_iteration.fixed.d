int total(R)(R scores)
{
	int sum;
	foreach (score; scores)
		sum += score;
	return sum;
}
