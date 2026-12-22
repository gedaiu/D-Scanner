int fee(bool express)
{
	int price;
	if (express) price = 5;
	else price = 5; /+
^^^^^^^^^^^^^^^^ [warn]: 'Else' branch is identical to 'Then' branch. +/
	return price;
}
