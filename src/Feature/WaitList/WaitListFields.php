<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\WaitList;

use PerfectConsign\Shared\Scalar\PhoneFormat;

final class WaitListFields
{
    /**
     * @return array{first: string, last: string, email: string, phone: string, width: int|null, depth: int|null, notes: string|null}
     */
    public function create(
        string $firstName,
        string $lastName,
        string $email,
        string $phone,
        string $width,
        string $depth,
        string $notes,
    ): array {
        $size = $this->size($width, $depth);

        return [
            'first' => $this->personName($firstName, 'first'),
            'last' => $this->personName($lastName, 'last'),
            'email' => $this->email($email),
            'phone' => $this->phone($phone),
            'width' => $size['width'],
            'depth' => $size['depth'],
            'notes' => $this->notes($notes),
        ];
    }

    /**
     * @return array{first: string, last: string, email: string, phone: string, width: int|null, depth: int|null, status: string, notes: string|null}
     */
    public function update(
        string $firstName,
        string $lastName,
        string $email,
        string $phone,
        string $width,
        string $depth,
        string $status,
        string $notes,
    ): array {
        $fields = $this->create($firstName, $lastName, $email, $phone, $width, $depth, $notes);

        return [
            'first' => $fields['first'],
            'last' => $fields['last'],
            'email' => $fields['email'],
            'phone' => $fields['phone'],
            'width' => $fields['width'],
            'depth' => $fields['depth'],
            'status' => $this->status($status),
            'notes' => $fields['notes'],
        ];
    }

    private function personName(string $value, string $part): string
    {
        if ($value === '') {
            throw new \InvalidArgumentException('a ' . $part . ' name is required');
        }

        return $value;
    }

    private function email(string $value): string
    {
        if ($value === '') {
            throw new \InvalidArgumentException('an email is required');
        }
        if (strlen($value) > 200 || preg_match('/^[^@\s]+@[^@\s]+\.[^@\s]+$/', $value) !== 1) {
            throw new \InvalidArgumentException('that email is not an email address');
        }

        return $value;
    }

    private function phone(string $value): string
    {
        $value = PhoneFormat::normalize($value);
        if ($value === '') {
            throw new \InvalidArgumentException('a phone number is required');
        }
        if (strlen($value) > 40) {
            throw new \InvalidArgumentException('that phone is too long');
        }

        return $value;
    }

    private function notes(string $value): ?string
    {
        if ($value === '') {
            return null;
        }
        if (strlen($value) > 2000) {
            throw new \InvalidArgumentException('those notes are too long');
        }

        return $value;
    }

    /**
     * @return array{width: int|null, depth: int|null}
     */
    private function size(string $width, string $depth): array
    {
        $across = $this->feet($width);
        $back = $this->feet($depth);
        if (($across === null) !== ($back === null)) {
            throw new \InvalidArgumentException('preferred size is whole feet');
        }

        return ['width' => $across, 'depth' => $back];
    }

    private function feet(string $value): ?int
    {
        if ($value === '') {
            return null;
        }
        if (preg_match('/^[1-9][0-9]{0,3}$/', $value) !== 1) {
            throw new \InvalidArgumentException('preferred size is whole feet');
        }

        return (int) $value;
    }

    private function status(string $value): string
    {
        if (!in_array($value, ['waiting', 'contacted', 'placed', 'declined'], true)) {
            throw new \InvalidArgumentException('that status is not on the wait list');
        }

        return $value;
    }
}
