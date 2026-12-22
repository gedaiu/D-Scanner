bool mayRead(bool member, bool active, bool admin)
{
	return member && active || admin; /+
	       ^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Use parenthesis to clarify this expression. +/
}
