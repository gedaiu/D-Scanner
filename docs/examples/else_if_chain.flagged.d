int fee(int weight)
{
	int price;
	if (weight < 1) price = 2; /+
	^^ [warn]: If chain with 4 branches only picks a value; extract a function with early returns. +/
	else if (weight < 5) price = 4;
	else if (weight < 10) price = 6;
	else price = 8;
	return price;
}
