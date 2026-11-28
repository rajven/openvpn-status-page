<?php

error_reporting(0);
ini_set('display_errors', 0);

session_start();

define("CONFIG", 1);

require_once 'functions.php';

// Подключаем конфигурационный файл
$config_file = __DIR__ . '/config.php';
if (!file_exists($config_file)) {
    die("Configuration file not found: $config_file");
}

$servers = require $config_file;

// Проверяем AJAX-запрос
if (empty($_SERVER['HTTP_X_REQUESTED_WITH']) || $_SERVER['HTTP_X_REQUESTED_WITH'] !== 'XMLHttpRequest') {
    http_response_code(403);
    die(json_encode(['success' => false, 'message' => 'Direct access not allowed']));
}

// Проверяем CSRF-токен
if (empty($_POST['csrf']) || !is_string($_POST['csrf'])
    || !hash_equals($_SESSION['csrf_token'] ?? '', $_POST['csrf'])) {
    http_response_code(403);
    die(json_encode(['success' => false, 'message' => 'Invalid CSRF token']));
}

// Обработка POST-данных
$server_name = $_POST['server'] ?? null;
$action = $_POST['action'] ?? null;
$client_name = $_POST['client'] ?? null;

if (!isset($servers[$server_name])) {
    die(json_encode(['success' => false, 'message' => 'Invalid server']));
}

// Имя клиента уходит в путь CCD-файла — валидируем жёстко
if (!isValidUsername((string)$client_name)) {
    die(json_encode(['success' => false, 'message' => 'Invalid client name']));
}

$server = $servers[$server_name];
$result = false;

try {
    switch ($action) {
        case 'ban':
            $result = banClient($server, $client_name);
            break;
        case 'revoke':
            $result = revokeClient($server, $client_name);
            break;
        case 'unban':
            $result = unbanClient($server, $client_name);
            break;
        case 'renew':
            $result = process_renew_user($servers, $server_name, $client_name);
            break;
        case 'add':
            $result = process_create_user($servers, $server_name, $client_name);
            break;
        case 'remove':
            $result = removeCCD($server, $client_name);
            break;
        case 'passwd':
            $password = (string)($_POST['password'] ?? '');
            if (!isValidPassword($password)) {
                die(json_encode(['success' => false, 'message' => 'Invalid password: use 8-128 characters without colons or control characters']));
            }
            if (empty($server['user_passwd'])) {
                die(json_encode(['success' => false, 'message' => 'Password auth is not configured for this server (passwd param missing)']));
            }
            $result = passwdClient($server, $client_name, $password);
            break;
        case 'del_passwd':
            if (empty($server['user_passwd'])) {
                die(json_encode(['success' => false, 'message' => 'Password auth is not configured for this server (passwd param missing)']));
            }
            $result = passwdClientDelete($server, $client_name);
            break;
        default:
            throw new Exception('Invalid action');
    }
    // Сбрасываем кэш для конкретного сервера
    if (isset($_SESSION['cached_status'][$server_name])) {
        unset($_SESSION['cached_status'][$server_name]);
    }
    $_SESSION['last_request_time'][$server_name] = 0;
    echo json_encode(['success' => $result]);
} catch (Exception $e) {
    echo json_encode(['success' => false, 'message' => $e->getMessage()]);
}

exit;

