<?php
session_start();

function dieAjaxError($message) {
    header('HTTP/1.0 403 Forbidden');
    header('Content-Type: application/json');
    die(json_encode(['success' => false, 'message' => $message]));
}

// Проверка AJAX-запроса
if (empty($_SERVER['HTTP_X_REQUESTED_WITH']) || strtolower($_SERVER['HTTP_X_REQUESTED_WITH']) !== 'xmlhttprequest') {
    dieAjaxError('Direct access not allowed');
}

define("CONFIG", 1);

$config_file = __DIR__ . '/config.php';
if (!file_exists($config_file)) {
    dieAjaxError("Configuration file not found: $config_file");
}

$servers = require $config_file;
require_once 'functions.php';

// Получаем данные POST в JSON
$input = json_decode(file_get_contents('php://input'), true);

// CSRF проверка (токен приходит в JSON-теле)
if (empty($input['csrf']) || !is_string($input['csrf'])
    || !hash_equals($_SESSION['csrf_token'] ?? '', $input['csrf'])) {
    dieAjaxError('Invalid CSRF token');
}

$server_name = $input['server'] ?? '';
$username    = $input['username'] ?? '';
$config      = $input['config'] ?? '';

if (!isset($servers[$server_name]) || !isValidUsername($username) || $config === null) {
    dieAjaxError('Invalid parameters');
}

// CCD-файл
$ccd_file = $servers[$server_name]['ccd'] . "/" . $username;

// Путь к скрипту
$script_path = PUT_USER_CCD;

// Команда для записи через stdin
// printf, а не echo: конфиг, начинающийся с "-n"/"-e", echo съел бы как флаг
$command = sprintf(
    "printf '%%s\\n' %s | sudo %s %s - 2>&1",
    escapeshellarg($config),
    escapeshellcmd($script_path),
    escapeshellarg($ccd_file)
);

exec($command, $output, $return_var);

if ($return_var !== 0) {
    dieAjaxError(implode("\n", $output));
}

// Успешно
header('Content-Type: application/json');
echo json_encode(['success' => true, 'message' => 'Config saved successfully']);
