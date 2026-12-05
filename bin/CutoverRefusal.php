<?php

declare(strict_types=1);

/**
 * PC2 refused a PC1 event. The load stops: nothing is forced (plan section 6).
 * The message names the day, the PC1 event and PC2's own reason.
 */
final class CutoverRefusal extends RuntimeException
{
    public function __construct(public readonly string $day, public readonly string $event, Throwable $previous)
    {
        $reason = $previous instanceof self ? $previous->reason() : $previous->getMessage();
        parent::__construct($day . ' — ' . $event . ': ' . $reason, 0, $previous);
    }

    public function reason(): string
    {
        $previous = $this->getPrevious();

        return $previous instanceof self ? $previous->reason() : ($previous?->getMessage() ?? '');
    }
}
