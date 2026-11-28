<?php

defined('CONFIG') or die('Direct access not allowed');

require_once 'consts.php';

// config.php - конфигурация OpenVPN серверов
return [
    'server1' => [
	//Service name, i.e. openvpn-server@server1 => server1
        'name' => 'server1',
        'title' => 'Server1',
        'config' => '/etc/openvpn/server/server.conf',
        'ccd' => '/etc/openvpn/server/server/ccd',
        // Passwd file for auth-user-pass (see verify_client.sh).
        // Must match passwords["server1.conf"] in /etc/openvpn/server/cmd/config
//        'user_passwd' => '/etc/openvpn/server/server1/user.passwd',
        'port' => '3001',
        'host' => '127.0.0.1',
        'password' => 'password',
        'cfg_template' => 'server1.ovpn.template',
        'cert_index' => '/etc/openvpn/server/server/rsa/pki/index.txt',
        'ipp_file' => '/etc/openvpn/server/server/ipp.txt'
    ],
];
