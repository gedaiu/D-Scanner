class Queue { int first(); int last(); }

class QueueView /+
      ^^^^^^^^^ [warn]: Class `QueueView` only forwards calls to `queue`; use the field directly or alias this. +/
{
	Queue queue;

	int first() { return queue.first(); }
	int last() { return queue.last(); }
}
